"""Win32 and UI Automation implementation of Flick's foreground read/open/act contract."""
import ctypes,io,json,os,re,time
from pathlib import Path
import foreground

class Desktop:
    def __init__(self,session):
        import win32gui,win32api,win32process,uiautomation
        self.com=uiautomation.UIAutomationInitializerInThread()
        self.gui,self.api,self.process,self.auto=win32gui,win32api,win32process,uiautomation
        self.session=session
        self.ids={}
        self.seen={}
        self.view=''
        self.hwnd=None
    def focus(self):
        hwnd=self.gui.GetForegroundWindow()
        if not hwnd or self.process.GetWindowThreadProcessId(hwnd)[1]==os.getpid():
            raise RuntimeError('Bring the target window forward and try again.')
        return hwnd
    def shortcut(self,words):
        import quick
        try:
            pid=self.process.GetWindowThreadProcessId(self.hwnd)[1]
            process=self.api.OpenProcess(0x1000,False,pid)
            try:
                buf=ctypes.create_unicode_buffer(32768);length=ctypes.c_uint32(len(buf))
                if not ctypes.windll.kernel32.QueryFullProcessImageNameW(ctypes.c_void_p(int(process)),0,buf,ctypes.byref(length)):return None
                exe=Path(buf.value).name
            finally:process.Close()
        except Exception:return None
        return quick.shortcut(words,exe)
    def guard(self):
        if self.session.stopped.is_set():raise InterruptedError()
        if self.focus()!=self.hwnd or self.gui.GetWindowRect(self.hwnd)!=self.bounds:
            raise RuntimeError('The front window changed. Stopped before the next step.')
    def read(self):
        from PIL import ImageGrab
        self.hwnd=self.focus()
        self.bounds=self.gui.GetWindowRect(self.hwnd)
        x,y,r,b=self.bounds
        if min(r-x,b-y)<10 or (r-x)*(b-y)>36000000:raise RuntimeError('Resize the window first.')
        self.title=self.gui.GetWindowText(self.hwnd)
        root=self.auto.ControlFromHandle(self.hwnd)
        self.app=self.title.split(' - ')[-1] or self.gui.GetClassName(self.hwnd)
        lines=['# window '+json.dumps(self.title,ensure_ascii=False)]
        self.seen={};self.ids={}
        limit=time.monotonic()+.65
        try:
            for c,_ in self.auto.WalkControl(root,maxDepth=14):
                if time.monotonic()>limit or len(self.ids)>=160:break
                if c.IsOffscreen or c.IsPassword:continue
                role=c.ControlTypeName.removesuffix('Control')
                name=c.Name or ''
                if role=='Edit':
                    try:name+=' '+str(c.GetValuePattern().Value or '')
                    except Exception:pass
                if not name.strip() and role not in ('Edit','Button'):continue
                role={'Text':'StaticText','Edit':'TextField'}.get(role,role)
                key='e'+str(len(self.ids)+1)
                name=' '.join(name.split())[:200]
                self.ids[key]=c;self.seen[key]=(role,name)
                line=key+' '+role+' '+json.dumps(name,ensure_ascii=False)
                lines.append(line)
                if c.HasKeyboardFocus:lines.append('# focus: '+line)
        except Exception:pass # Canvas-only applications still supply a picture.
        self.guard()
        image=ImageGrab.grab(bbox=self.bounds,all_screens=True)
        image.thumbnail((1440,1080))
        self.size=image.size
        buf=io.BytesIO();image.convert('RGB').save(buf,'JPEG',quality=85)
        self.image=buf.getvalue()
        self.guard()
        self.view='\n'.join(lines)
        return self.view
    def point(self,ref):
        x,y,r,b=self.bounds
        if isinstance(ref,list):
            u,v=ref;w,h=self.size
            if not (0<=u<w and 0<=v<h):raise ValueError('Point outside the window.')
            return x+int(u*(r-x)/w),y+int(v*(b-y)/h)
        key=self.resolve(ref)
        rect=self.ids[key].BoundingRectangle
        return (rect.left+rect.right)//2,(rect.top+rect.bottom)//2
    def resolve(self,ref):
        if ref in self.ids:return ref
        hits=[k for k,(_,label) in self.seen.items() if label.casefold()==str(ref).casefold()]
        if len(hits)!=1:raise ValueError('Choose one visible control.')
        return hits[0]
    def verify_point(self,point):
        self.guard()
        hwnd=self.gui.WindowFromPoint(point)
        if hwnd!=self.hwnd and not self.gui.IsChild(self.hwnd,hwnd):
            raise RuntimeError('A different window covers that control.')
    def open(self,name):
        import background
        name=name.strip().casefold()
        if re.search(r'cmd|terminal|powershell|script|regedit|command prompt|^run$',name):raise ValueError('Open this app yourself.')
        hits=[t for title,t in background.windows() if name in (title.casefold(),title.split(' - ')[-1].casefold())]
        if len(hits)>1:raise ValueError('More than one window matches. Use its full title.')
        if hits:self.gui.SetForegroundWindow(hits[0][0])
        else:
            apps={'calculator':'calc.exe','notepad':'notepad.exe','paint':'mspaint.exe','file explorer':'explorer.exe'}
            if name in apps:
                root=Path(os.environ['SYSTEMROOT'])
                path=(root if name=='file explorer' else root/'System32')/apps[name]
            else:
                matches=[p for var in ['APPDATA','PROGRAMDATA'] for p in (Path(os.environ[var])/'Microsoft/Windows/Start Menu/Programs').rglob('*.lnk') if p.stem.casefold()==name]
                if len(matches)!=1:raise ValueError('No unique installed app matches that name.')
                path=matches[0]
            os.startfile(str(path))
        for _ in range(25):
            if self.session.stopped.wait(.08):raise InterruptedError()
            if self.gui.GetForegroundWindow()!=self.hwnd:break
    def risk(self,step,words):
        reason=foreground.consequence({'steps':[step]},self.seen,self.view,words)
        if reason:return reason
        if 'drag' in step:return 'Drag across the current window'
        for op in ('click','selectRow','set'):
            if op in step:
                ref=step[op]
                if isinstance(ref,list):return 'Click at '+str(ref)+' in '+self.title
                role,name=self.seen[self.resolve(ref)]
                if not name or re.search(r'(?i)send|pay|buy|post|delete|remove|allow|publish|install|submit|share|order|confirm|sign in|save|discard|apply|accept|upload',name):
                    return op+' '+(name or role)
        key=step.get('key','').lower()
        if key and key not in ('ctrl+c','ctrl+f','ctrl+a','ctrl+l','ctrl+tab','escape','tab','down','up','left','right','f11','ctrl+-','ctrl+=','ctrl+0'):
            return 'Press '+key+' in '+self.title
        if 'type' in step or 'set' in step:
            return 'Enter '+json.dumps(step.get('type',step.get('value',''))[:160])+' in '+self.title
    def act(self,step):
        self.guard()
        if 'wait' in step:self.session.stopped.wait(step['wait']/1000);return
        if 'key' in step:
            if any(self.api.GetAsyncKeyState(v)&0x8000 for v in (16,17,18,91,92)):
                raise RuntimeError('Release the modifier keys and try again.')
            codes={'cmd':17,'ctrl':17,'control':17,'alt':18,'shift':16,'return':13,'enter':13,'tab':9,'escape':27,'esc':27,'space':32,'backspace':8,'delete':46,'left':37,'up':38,'right':39,'down':40,'home':36,'end':35,'pageup':33,'pagedown':34,'-':189,'=':187}
            codes.update({f'f{i}':111+i for i in range(1,13)})
            keys=[codes.get(k,ord(k.upper()) if re.fullmatch('[a-z0-9]',k) else None) for k in step['key'].lower().split('+')]
            if not all(keys) or len(keys)>4:raise ValueError('Unsupported shortcut.')
            down=[]
            try:
                for key in keys:self.api.keybd_event(key,0,0,0);down.append(key)
            finally:
                for key in reversed(down):self.api.keybd_event(key,0,2,0)
            return
        if 'type' in step:
            # Unicode input, never parse dictated braces as shortcut syntax.
            send_text(step['type'],self.guard);return
        if 'set' in step:
            c=self.ids[self.resolve(step['set'])]
            if c.IsPassword or not c.GetValuePattern().SetValue(step['value'],waitTime=0):raise ValueError('Field did not accept the edit.')
            return
        if 'drag' in step:
            points=[self.point(ref) for ref in step['drag']]
            self.verify_point(points[0]);self.api.SetCursorPos(points[0])
            self.api.mouse_event(2,0,0,0,0)
            try:
                for a,b in zip(points,points[1:]):
                    for j in range(1,9):
                        point=tuple(round(x+(y-x)*j/8) for x,y in zip(a,b))
                        self.verify_point(point);self.api.SetCursorPos(point);time.sleep(.008)
            finally:self.api.mouse_event(4,0,0,0,0)
            return
        ref=step.get('click',step.get('selectRow',step.get('scroll')))
        if ref is None:raise ValueError('Use the visible menu button or shortcut instead.')
        point=self.point(ref or [n//2 for n in self.size])
        self.verify_point(point);self.api.SetCursorPos(point)
        if 'scroll' in step:
            self.api.mouse_event(0x800,0,0,-120*max(-10,min(10,round(step.get('dy',360)/120))),0);return
        self.api.mouse_event(2,0,0,0,0);self.api.mouse_event(4,0,0,0,0)

def send_text(text,guard):
    # INPUT is 40 bytes on Windows x64. KEYBDINPUT shares a union with MOUSEINPUT.
    class Input(ctypes.Structure):
        _fields_=[('kind',ctypes.c_uint32),('pad',ctypes.c_uint32),('vk',ctypes.c_uint16),('scan',ctypes.c_uint16),
                  ('flags',ctypes.c_uint32),('rest',ctypes.c_byte*24)]
    raw=text.encode('utf-16-le')
    for offset in range(0,len(raw),128):
        guard()
        events=[]
        for i in range(offset,min(len(raw),offset+128),2):
            code=int.from_bytes(raw[i:i+2],'little')
            events.extend([Input(1,0,0,code,4),Input(1,0,0,code,6)])
        if ctypes.windll.user32.SendInput(len(events),(Input*len(events))(*events),40)!=len(events):
            raise RuntimeError('Windows refused keyboard input.')
