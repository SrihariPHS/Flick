"""Flick's computer use on Cua Driver: one warm driver process, answering as cu3.Engine does.

Everything above (safety questions, checking, prompts) reads the same replies as before. Only what is beneath changes.
The driver is MIT licensed, see ThirdParty/CuaDriver. Its pinned version is in cua-driver.sh.
"""
import json, os, queue, re, subprocess, threading, time

PROGRAM='cua-driver'
ROLES={'StaticText':'Text'}
# Never listed: the window's own traffic lights, scroll bars and menus that are closed.
SKIPPED={'AXMenuBar','AXMenuBarItem','AXColumn','AXScrollBar'}
TRAFFIC={'AXCloseButton','AXMinimizeButton','AXFullScreenButton','AXZoomButton'}
TOGGLES={'CheckBox','RadioButton','Switch','Toggle'}
FIELDS={'TextField','TextArea','ComboBox','SearchField'}
SECRET='AXSecureTextField'
# The driver would hold each of these up to a second in case a window opens. Flick looks for itself (settle), far sooner.
QUICK={'click','type_text','press_key','set_value','scroll','drag'}

def beside():
    """The driver, when this copy of Flick was built with it."""
    path=os.path.join(os.path.dirname(os.path.realpath(__file__)),PROGRAM)
    return path if os.path.isfile(path) else os.environ.get('FLICK_CUA') or ''

def environment():
    data=os.environ.get('FLICK_DATA') or os.path.expanduser('~/Library/Application Support/Flick Cua')
    # Nothing is sent home and nothing updates itself. What the driver keeps stays in Flick's own folder.
    return dict(os.environ,CUA_DRIVER_RS_TELEMETRY_ENABLED='false',CUA_DRIVER_RS_UPDATE_CHECK='false',CUA_DRIVER_RS_HOME=os.path.join(data,'driver'))

def quoted(text,most=200):
    text=' '.join(str(text).split()).replace('"',"'")
    return text if len(text)<=most else text[:most]+'…'

class Failed(Exception):
    """A step that did nothing, or may not have (sure=False), with words the model can act on."""
    def __init__(self,why,sure=True):super().__init__(why);self.sure=sure
class Needs(Exception):
    """A button that wants the user's yes first."""
class Held(Exception):pass

class Window:
    """One read of one window: lines in Flick's words, and what each ID stands for now."""
    def __init__(self,pid,wid,title):
        self.pid=pid;self.wid=wid;self.title=title;self.lines=[];self.items={};self.modal=False;self.focused=None;self.ids=set();self.others=[];self.stale=False

def render(state,window,number):
    """The driver's elements as cu3 writes them. number(key) keeps one ID for one thing from read to read."""
    elements=state.get('elements') or []
    kids={}
    for e in elements:kids.setdefault(e.get('parent_index'),[]).append(e)
    seen={};rows=[0]
    def said(e):
        """All the words inside, for a row."""
        own=e.get('value') if e.get('role')=='AXStaticText' else None
        return [str(own)] if own else [w for k in kids.get(e['element_index'],[]) for w in said(k)]
    def add(e,depth,text):
        role=e.get('role','');label=e.get('label') or e.get('title') or e.get('description') or ''
        key=(role,label if role not in ('AXRow','AXCell') else text)
        seen[key]=seen.get(key,0)+1
        name='e%d'%number(key+(seen[key],))
        window.items[name]=dict(e,label=label,shown=text)
        window.lines.append(f'{"  "*depth}{name} {text}')
        return name
    def walk(e,depth):
        role=e.get('role','')
        if role in SKIPPED or e.get('subrole') in TRAFFIC:return
        short=role[2:];label=e.get('label') or e.get('title') or e.get('description') or '';value=e.get('value')
        if role in ('AXSheet','AXDialog') or e.get('subrole') in ('AXDialog','AXSystemDialog') or e.get('modal'):
            window.modal=True
            if role=='AXSheet':window.lines.append(f'# sheet "{quoted(label,40)}" (answer it first)')
        if role in ('AXWindow','AXGroup','AXScrollArea','AXSheet','AXSplitGroup','AXLayoutArea','AXUnknown','AXCell','AXRow','AXTable','AXList','AXOutline') and role!='AXRow':
            for k in kids.get(e['element_index'],[]):walk(k,depth)
            return
        if role=='AXRow':
            rows[0]+=1;words=' | '.join(quoted(w,80) for w in said(e))
            add(e,depth,f'Row[r{rows[0]}]'+(f' "{words}"' if words else '')+(' *selected' if e.get('selected') else ''))
            # Its controls are still pressed on their own. Its words are already said.
            def controls(node):
                for k in kids.get(node['element_index'],[]):
                    if k.get('role') not in ('AXStaticText','AXCell','AXGroup'):walk(k,depth+1)
                    else:controls(k)
            controls(e);return
        secret=e.get('subrole')==SECRET
        text=ROLES.get(short,short)
        if short=='StaticText':
            if not (value or label):return
            text+=f' "{quoted(value or label,600)}"'
        elif short in TOGGLES:
            text+=(f' "{quoted(label)}"' if label else '')+(' on' if str(value) in ('1','True','true') else ' mixed' if str(value)=='2' else ' off')
        else:
            if label:text+=f' "{quoted(label)}"'
            if secret:text+=' (password, never read or typed)'
            elif value not in (None,'') and short not in ('Heading','Button','Link') and str(value)!=label:
                text+=f' = "{quoted(value,1500 if short in FIELDS else 200)}"'
            if e.get('min_value') is not None:text+=f' [{e["min_value"]:g}..{e["max_value"]:g}]'
        if e.get('focused'):text+=' *focused'
        if e.get('selected') and short not in TOGGLES:text+=' *selected'
        if e.get('enabled') is False:text+=' (disabled)'
        name=add(e,depth,text)
        if e.get('focused'):window.focused=name
        # A button, link or heading has already said what is inside it.
        if short not in ('Button','Link','Heading','PopUpButton'):
            for k in kids.get(e['element_index'],[]):walk(k,depth+1)
    for top in kids.get(None,[]):walk(top,0)

class Engine:
    """Same face as cu3.Engine: ready(), call(name,args,host,held,limit), close()."""
    def __init__(self,program,trusted=lambda:True):
        self.program=program;self.trusted=trusted;self.child=None;self.replies=queue.Queue();self.number=0;self.broken=False
        self.starting=threading.RLock();self.opener=None;self.shown={};self.ids={};self.windows={};self.last={}
    def ready(self):
        with self.starting:
            if self.child and self.child.poll() is None:return True
            return self.start()
    def start(self):
        if self.broken or not os.path.isfile(self.program) or not self.trusted():return False
        self.replies=queue.Queue()
        try:
            # --direct keeps it our own child, so it works under the permission Flick was given and ends when Flick does.
            self.child=subprocess.Popen([self.program,'mcp','--direct','--legacy-mcp','--cursor-reduced-motion','on'],env=environment(),
                                        stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True)
            def pump(child,replies):
                for line in child.stdout:
                    try:replies.put(json.loads(line))
                    except ValueError:pass
                replies.put(None)
            threading.Thread(target=pump,args=(self.child,self.replies),daemon=True).start()
            self.rpc('initialize',dict(protocolVersion='2025-06-18',capabilities={},clientInfo=dict(name='Flick',version='1')),8)
            return True
        except (OSError,Failed):self.broken=True;self.close();return False
    def close(self):
        child,self.child=self.child,None
        if not child:return
        try:child.stdin.close();child.wait(timeout=2)
        except (OSError,subprocess.TimeoutExpired):child.kill()
    def rpc(self,method,params,limit=20):
        self.number+=1;number=self.number
        try:
            self.child.stdin.write(json.dumps(dict(jsonrpc='2.0',id=number,method=method,params=params))+'\n');self.child.stdin.flush()
            end=time.monotonic()+limit
            while True:
                reply=self.replies.get(timeout=max(.01,end-time.monotonic()))
                if reply is None:raise Failed('The controls stopped. Check the current state before continuing.',False)
                if reply.get('id')==number:break
        except queue.Empty:
            self.close();raise Failed('The app took too long to answer, so this may not have finished. Check the current state before continuing.',False)
        except (OSError,ValueError,AttributeError):
            self.close();raise Failed('The controls stopped. Check the current state before continuing.',False)
        if 'error' in reply:raise Failed(str(reply['error'].get('message','failed'))[:200])
        return reply.get('result') or {}
    def tool(self,name,**args):
        if name in QUICK:args.setdefault('post_action_wait','none')
        result=self.rpc('tools/call',dict(name=name,arguments=args))
        if result.get('isError'):raise Failed(words(result)[:240] or name+' failed')
        return result
    def data(self,name,**args):return self.tool(name,**args).get('structuredContent') or {}

    # Reading
    def find(self,app,title=None):
        """The window to work in: the one already being worked in, else the app's frontmost."""
        listed=[w for w in self.data('list_windows',app=app).get('windows',[]) if w.get('layer',0) in (0,8) and w.get('kind') not in ('window_sharing_indicator','passive_popup')]
        exact=[w for w in listed if w.get('app_name','').casefold()==app.casefold()]
        listed=exact or listed
        if not listed:raise Failed(f'no window "{app}". It has no open window: open it first')
        listed.sort(key=lambda w:(not w.get('on_current_space',True),w.get('layer')!=8,-(w.get('z_index') or 0)))
        if title is not None:
            chosen=[w for w in listed if title.casefold() in w.get('title','').casefold()]
            if not chosen:raise Failed(f'no window "{title}"')
            return chosen[0],listed
        kept=self.last.get(app)
        return next((w for w in listed if w['window_id']==kept and not any(o.get('layer')==8 for o in listed)),listed[0]),listed
    def read(self,app,title=None):
        chosen,listed=self.find(app,title)
        self.last[app]=chosen['window_id']
        for attempt in range(6):
            state=self.data('get_window_state',pid=chosen['pid'],window_id=chosen['window_id'],include_screenshot=False,tree_format='elements',max_elements=900)
            window=Window(chosen['pid'],chosen['window_id'],state.get('window_title') or chosen.get('title',''))
            ids=self.ids.setdefault(app,{})
            render(state,window,lambda key:ids.setdefault(key,len(ids)+1))
            # A page that has only just opened may not have described itself yet.
            if not (attempt<5 and any(i.get('role')=='AXWebArea' and not any(x.get('parent_index')==i['element_index'] for x in window.items.values()) for i in window.items.values())):break
            time.sleep(.15)
        window.others=[w.get('title','') for w in listed if w['window_id']!=chosen['window_id'] and w.get('title')]
        window.ids={w['window_id'] for w in listed}
        window.truncated=bool(state.get('truncated'))
        self.windows[app]=window
        return window
    def settle(self,app,before,most=.3):
        """After a press: look until something has changed, or until it is plain nothing will.

        One changed look is enough: the reply to the whole action is read afresh, and a later step waits for what it names.
        """
        def shows(w):return (w.wid,w.ids,[l.replace(' *focused','') for l in w.lines])
        end=time.monotonic()+most
        while True:
            try:window=self.read(app)
            except Failed:return before  # the press closed the only window
            opened=window.ids-before.ids
            if opened and window.wid not in opened:
                self.last[app]=max(opened);window=self.read(app)
            if shows(window)!=shows(before) or time.monotonic()>end:return window
            time.sleep(.01)
    def text(self,window,args={}):
        head=[f'# window "{quoted(window.title,80)}"'+(' (modal: answer it first)' if window.modal else '')]
        if window.others:head.append('# other windows ({window:"title"} step switches): '+', '.join(f'"{quoted(t,60)}"' for t in window.others))
        lines=window.lines;find=str(args.get('find') or '').casefold()
        if find:lines=[l for l in lines if find in l.casefold()] or [f'# nothing here says "{quoted(find,60)}"']
        if window.truncated:head.append('# window note: only part of this window is listed; state with find searches it')
        return '\n'.join(head+lines)
    def state(self,args):
        app=args['app']
        if args.get('menu') is not None:
            return self.menu(app,args['menu'])
        window=self.read(app,args.get('window'))
        if args.get('read'):
            item=window.items.get(args['read'])
            if not item:raise Failed('unknown id')
            if item.get('subrole')==SECRET:raise Failed('That is a password field, which Flick never reads.')
            return reply(str(item.get('value') or item.get('label') or ''))
        elements=[dict(id=k,role=v.get('role','')[2:],label=v['label']) for k,v in window.items.items() if k==window.focused]
        return reply(self.text(window,args),dict(window=dict(title=window.title,modal=window.modal,sheet=window.modal),focused=window.focused,elements=elements))
    def menu(self,app,path):
        parts=[p.strip() for p in str(path).split('>') if p.strip()]
        chosen,_=self.find(app)
        # Naming an item that isn't there makes the driver list what is, without pressing anything.
        try:self.tool('invoke_menu',pid=chosen['pid'],window_id=chosen['window_id'],path=(parts or ['?'])+['?'])
        except Failed as e:return reply(str(e))
        return reply('No menu there.')

    # Acting
    def open(self,args):
        app=args['app'];more=dict(urls=[args['file']]) if args.get('file') else {}
        key='bundle_id' if re.fullmatch(r'[\w-]+(\.[\w-]+){2,}',app) else 'name'
        if not args.get('file'):
            # Opening what is already open must not ask the app for another window.
            try:self.find(app);return self.state(dict(app=app))
            except Failed:pass
        try:self.tool('launch_app',**{key:app},**more)
        except Failed as e:raise Failed('no installed app: '+str(e))
        end=time.time()+8
        while True:
            try:return self.state(dict(app=app))
            except Failed:
                if time.time()>end:raise
                time.sleep(.1)
    def act(self,args,host,held):
        app=args['app'];steps=args['steps'];ran=0
        guard=host.get('stop_before');allow={a.casefold() for a in host.get('allow') or []}
        def permit(label):
            if guard and label and label.casefold() not in allow and re.search(guard,label,re.I):raise Needs(label)
        def check():
            if held():raise Held
        try:window=self.windows.get(app) or self.read(app)
        except Failed as e:return failure(0,str(e))
        dirty=False
        try:
            for i,step in enumerate(steps):
                check()
                window=self.step(app,window,step,dirty,permit,check,host)
                dirty=True;ran=i+1
        except Held:return failure(ran,'stopped')
        except Needs as e:
            return dict(reply(''),structuredContent=dict(act=dict(ran=ran),needs_yes=dict(label=str(e))))
        except Failed as e:return failure(ran,str(e),e.sure)
        return dict(reply(''),structuredContent=dict(act=dict(ran=ran)))
    def locate(self,app,window,target,dirty,check,wants=None,limit=3.0):
        """The control a step names, waiting for it when an earlier step is about to bring it up."""
        if isinstance(target,list):raise Failed('bad step: a spot on the screen is not supported here. Use a control ID or label')
        end=time.monotonic()+limit
        while True:
            if re.fullmatch(r'e\d+',str(target)):
                item=window.items.get(target)
                if item:return window,item
                if not dirty:raise Failed('unknown id. Use the IDs in this read')
            else:
                name=str(target).strip().casefold()
                pool=[v for v in window.items.values() if wants is None or v.get('role','')[2:] in wants]
                for test in (lambda v:v['label'].strip().casefold()==name,
                             lambda v:str(v.get('value') or '').strip().casefold()==name,
                             lambda v:v.get('role')=='AXRow' and v['shown'].partition('"')[2].casefold().startswith(name)):
                    found=[v for v in pool if test(v)]
                    # A button's own words are listed once more as text inside it.
                    found=[v for v in found if v.get('role')!='AXStaticText'] or found
                    if len(found)>1:raise Failed(f'"{target}" fits {len(found)} things. Use the ID')
                    if found:return window,found[0]
            if time.monotonic()>end:raise Failed(f'nothing labelled "{target}" here')
            check();time.sleep(.1);window=self.read(app)
    def step(self,app,window,step,dirty,permit,check,host):
        """One step. Returns the window as last read."""
        verb=next((v for v in ('click','double_click','right_click','hover','set','type','key','menu','scroll','scroll_to','select','replace','wait_for','wait_gone','window','wait','quit','drag') if v in step),None)
        if not verb:raise Failed('bad step: '+', '.join(step))
        target=step[verb]
        def send(name,item=None,**args):
            """By the control's handle when there is one. A handle that has gone stale is looked up once more."""
            nonlocal window
            for attempt in (0,1):
                where=dict(element_token=item['element_token']) if item else dict(pid=window.pid,window_id=window.wid)
                try:return self.tool(name,**where,**args)
                except Failed as e:
                    if attempt or not item or not re.search(r'(?i)stale|snapshot|element_token|superseded|unknown element',str(e)):raise
                    ident=next(k for k,v in window.items.items() if v is item)
                    window=self.read(app);item=window.items.get(ident)
                    if not item:raise Failed('unknown id. That control has gone')
        if verb in ('click','double_click','right_click','hover'):
            window,item=self.locate(app,window,target,dirty,check)
            if verb=='hover':send('click',item,action='show_alternate_ui');return window
            if item.get('enabled') is False:raise Failed(f'"{item["label"]}" is disabled')
            permit(item['label'])
            if window.stale:
                window=self.read(app);item=window.items.get(next((k for k,v in window.items.items() if v['label']==item['label'] and v.get('role')==item.get('role') and (not str(target).startswith('e') or k==target)),''),item)
            before=window
            if verb=='right_click':send('click',item,button='right')
            elif verb=='double_click':send('click',item,count=2)
            elif item.get('role')=='AXRow' and 'AXPress' not in (item.get('actions') or []):send('click',item,action='pick')
            else:
                more=dict(modifier=str(step['mods']).split('+')) if step.get('mods') else {}
                for _ in range(max(1,min(100,int(step.get('times',1))))):
                    check();send('click',item,**more)
            return self.settle(app,before)
        elif verb=='set':
            window,item=self.locate(app,window,target,dirty,check,wants=None if str(target).startswith('e') else FIELDS|TOGGLES|{'PopUpButton','Slider','Incrementor','DateTimeArea','Row'})
            if item.get('subrole')==SECRET:raise Failed('value not settable: that is a password field, which Flick never types into')
            value=step.get('value');role=item.get('role','')[2:]
            if role in TOGGLES:
                wanted=str(value).lower() in ('true','1','on','yes')
                if role=='RadioButton' and not wanted:raise Failed('value not settable: choose another of them instead')
                if (str(item.get('value')) in ('1','True','true'))!=wanted:
                    permit(item['label']);send('click',item);return self.settle(app,window)
            else:
                ident=next(k for k,v in window.items.items() if v is item);web=item.get('in_web_content')
                if role=='PopUpButton':permit(str(value))
                if role=='Slider' and web:return self.slide(app,window,ident,value,check)
                if web and role in FIELDS:
                    # A page can show a value written straight into its field and never take it. Typed in, it does.
                    send('press_key',item,key='a',modifiers=['cmd'])
                    if str(value):self.tool('type_text',pid=window.pid,window_id=window.wid,text=str(value))
                    else:self.tool('press_key',pid=window.pid,window_id=window.wid,key='delete')
                else:
                    done=send('set_value',item,value=str(value)).get('structuredContent') or {}
                    if done.get('committed')=='not_committed':raise Failed('value not settable here: click it and type instead',False)
                if not (web or role=='PopUpButton'):window.stale=True;return window
                # Only what the page itself now shows counts.
                end=time.monotonic()+.6
                while True:
                    window=self.read(app);shown=str((window.items.get(ident) or {}).get('value') or '')
                    if shown.strip().casefold()==str(value).strip().casefold() or ident not in window.items:return window
                    if time.monotonic()>end:break
                    check();time.sleep(.04)
                if role=='PopUpButton' or not shown:raise Failed(f'it still shows "{quoted(shown,80)}"',False)
                window.lines.append(f'# the field shows "{quoted(shown,80)}" after typing "{quoted(value,80)}"')
                return window
        elif verb=='type':
            item=None
            if step.get('into'):
                window,item=self.locate(app,window,step['into'],dirty,check,wants=None if str(step['into']).startswith('e') else FIELDS)
            focus=item or window.items.get(window.focused or '')
            if dirty and not item:window=self.read(app);focus=window.items.get(window.focused or '')
            if focus and focus.get('subrole')==SECRET:raise Failed('value not settable: that is a password field, which Flick never types into')
            send('type_text',item,text=str(target));window.stale=True
        elif verb=='key':
            parts=[p.strip().lower() for p in str(target).split('+') if p.strip()]
            if not parts:raise Failed('unknown key')
            key={'enter':'return','esc':'escape','backspace':'delete'}.get(parts[-1],parts[-1]);mods=parts[:-1]
            if key in ('return','space') and dirty:
                # An earlier step may have brought up a question, which Return would answer.
                window=self.read(app)
                if window.modal:
                    for v in window.items.values():
                        if v.get('role')=='AXButton':permit(v['label'])
            if window.stale:window=self.read(app)
            send('press_key',None,key=key,**(dict(modifiers=mods) if mods else {}))
            # Only these are likely to bring something up.
            if key in ('return','space','escape') or mods:return self.settle(app,window)
            window.stale=True
        elif verb=='menu':
            parts=[p.strip() for p in str(target).split('>') if p.strip()]
            permit(parts[-1] if parts else '')
            chosen,listed=self.find(app)
            if len(parts)==2 and parts[0].casefold()=='window':return self.read(app,parts[1])
            self.tool('invoke_menu',pid=chosen['pid'],window_id=chosen['window_id'],path=parts)
            return self.settle(app,window)
        elif verb in ('scroll','scroll_to'):
            if verb=='scroll_to':
                window,item=self.locate(app,window,target,dirty,check)
                send('click',item,action='AXScrollToVisible');return window
            item=None
            if target not in (None,''):window,item=self.locate(app,window,target,dirty,check)
            to=step.get('to');dy=float(step.get('dy') or 0)
            if to in ('bottom','top'):send('scroll',item,direction='down' if to=='bottom' else 'up',by='page',amount=50)
            else:send('scroll',item,direction='down' if dy<0 else 'up',by='line',amount=max(1,min(50,int(abs(dy)) or 3)))
        elif verb in ('select','replace'):
            window,item=self.locate(app,window,target,dirty,check,wants=None if str(target).startswith('e') else FIELDS)
            if item.get('subrole')==SECRET:raise Failed('value not settable: password field')
            old=str(item.get('value') or '');find=str(step.get('find') or '')
            if verb=='select':raise Failed('bad step: selecting words is not supported here. Use replace or set')
            if not find or find not in old:raise Failed(f'nothing labelled "{find}" in that text')
            send('set_value',item,value=old.replace(find,str(step.get('with') or ''),-1 if step.get('all') else 1))
        elif verb in ('wait_for','wait_gone'):
            end=time.monotonic()+min(12,float(step.get('timeout') or 5));words_=str(target).casefold()
            while True:
                check();window=self.read(app)
                if any(words_ in l.casefold() for l in window.lines)==(verb=='wait_for'):break
                if time.monotonic()>end:raise Failed(f'"{target}" did not {"appear" if verb=="wait_for" else "go away"}',False)
                time.sleep(.1)
        elif verb=='window':return self.read(app,str(target))
        elif verb=='wait':
            end=time.monotonic()+min(10,float(target or 500)/1000 if float(target or 500)>20 else float(target))
            while time.monotonic()<end:check();time.sleep(.05)
        elif verb=='quit':self.tool('press_key',pid=window.pid,window_id=window.wid,key='q',modifiers=['cmd'])
        else:raise Failed('bad step: dragging is not supported here yet')
        return window

    def slide(self,app,window,ident,value,check):
        """A slider on a page takes the arrow keys, which the page hears as its own input. A value written to it, it does not."""
        def at():
            nonlocal window
            window=self.read(app);item=window.items.get(ident)
            if not item:raise Failed('unknown id. That slider has gone',False)
            return item,float(item.get('value'))
        try:wanted=float(value);item,now=at()
        except (TypeError,ValueError):raise Failed('needs a number')
        step=None
        for round_ in range(4):
            if abs(now-wanted)<1e-9:return window
            count=1 if step is None else min(200,max(1,round(abs(wanted-now)/step)))
            key='right' if wanted>now else 'left'
            for _ in range(count):
                check();self.tool('press_key',element_token=item['element_token'],key=key)
            time.sleep(.03);item,after=at()
            if after==now:break
            step=abs(after-now)/count;now=after
            if abs(now-wanted)<step/2:break
        if abs(now-wanted)<1e-9:return window
        raise Failed(f'the slider stops at {now:g}, not {wanted:g}',False)

    def call(self,name,args,host=None,held=lambda:False,limit=16):
        """cu3.Engine's call: (reply, how it ended)."""
        began=time.time();ended=''
        try:
            if not self.ready():raise Failed('The controls stopped. Check the current state before continuing.',False)
            if name=='apps':out=self.tool('list_apps')
            elif name=='open':out=self.open(args)
            elif name=='state':out=self.state(args)
            elif name=='act':
                out=self.act(args,host or {},held)
                if held():ended='held'
            else:raise Failed('not available')
        except Failed as e:out=failure(0,str(e),e.sure) if name=='act' else dict(content=[dict(type='text',text=str(e))],isError=True)
        path=os.environ.get('FLICK_CU3_LOG')
        if path:
            with open(path,'a') as f:print(json.dumps(dict(at=round(began,3),ms=round((time.time()-began)*1000),asked=dict(name=name,arguments=args),answer=words(out)[:1500],failed=bool(out.get('isError')))),file=f)
        return out,ended

def words(result):return '\n'.join(i.get('text','') for i in result.get('content',[]) if i.get('type')=='text')
def reply(text,data=None):
    out=dict(content=[dict(type='text',text=text)],isError=False)
    if data:out['structuredContent']=data
    return out
def failure(ran,why,sure=True):
    # cu3 reads why from after ") failed: ", and whether anything may have happened from its wording.
    return dict(content=[dict(type='text',text=f'step {ran+1} (act) failed: {why}' if sure else why)],isError=True,structuredContent=dict(act=dict(ran=ran)))
