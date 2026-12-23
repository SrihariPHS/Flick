"""Work behind the user's windows with cu-core 3, whose replies are turned into the text Flick's safety checks read.

Flick's own engine stays in charge of the front. This one runs a whole batch in one go, waits for what a step
brings up, and stops by itself before a button that needs the user's yes, however that button is reached.
"""
import json, os, re, socket, subprocess, tempfile, threading, time

# Both engines number controls from e1. An ID kept from the other one must never press anything, so these are apart.
BASE=70000
OWN=re.compile(r'^e(7\d{4,})(c\d+)?$')
PRESSED=('click','double_click','right_click','select','scroll_to')
ANY=re.compile(r'^e\d+(?:c\d+)?$')
TARGETS=('click','double_click','right_click','hover','drag','to','set','into','in','replace','select','scroll','scroll_to','expect','expect_gone')
LINE=re.compile(r'^((?:[+~-] )?)(\s*)e(\d+)((?:c\d+)?) (\w+)(.*)$')
BARE=re.compile(r'^((?:- )?)Text (".*)$')
MARK=re.compile(r'^(.*"|(?:\[[^\]]*\])?) (on|off|mixed)((?: \*?\(?\w[^"]*)?)$')

def outward(line):
    """One line as Flick's own engine would write it."""
    found=LINE.match(line)
    if not found:
        gone=BARE.match(line)
        return gone[1]+'StaticText = '+gone[2] if gone else line
    change,indent,number,column,role,rest=found.groups()
    if role=='Text':
        role='StaticText'
        # A text with nothing but its words is a value there, and a name here.
        if rest.startswith(' "') and '" = "' not in rest:rest=' ='+rest
    elif role in ('CheckBox','RadioButton','Switch','Toggle'):
        state=MARK.match(rest)
        if state:rest=state[1]+' = "'+dict(on='1',off='0',mixed='2')[state[2]]+'"'+state[3]
    return f'{change}{indent}e{BASE+int(number)}{column} {role}{rest}'

OPEN='# open menu (choose from it or press escape before using the window)'
def translate(text,data=None):
    """The whole reply, with what is asked and what has the keys said the way the checks look for it."""
    out=[];window=None
    for line in text.split('\n'):
        if re.match(r'^(?:[+~] )?# sheet "',line):
            if window is not None:
                title=re.match(r'^(.*?# window ".*")',out[window])
                out[window]=(title[1] if title else out[window])+' has a sheet open (answer it first; the window is hidden until it closes)'
            else:out.append('# window "" has a sheet open (answer it first; the window is hidden until it closes)')
            continue
        if line=='# open menu':line=OPEN
        if line.startswith('# columns: '):line+=' (name a row by its first column only, also one that is not listed)'
        if re.match(r'^(?:[+~] )?# window "',line):window=len(out)
        out.append(outward(line))
    # Its own mark stands after the last quote. Inside one, they are the app's words.
    focus=None
    if data and data.get('focused'):
        name='e'+str(BASE+int(re.sub(r'\D','',data['focused'].partition('c')[0])))
        focus=next((l for l in out if l.startswith(name+' ')),None)
        if not focus:
            it=next((e for e in data.get('elements') or [] if e.get('id')==data['focused']),{})
            focus=name+' '+it.get('role','Unknown')+' "'+str(it.get('label','')).replace('"',"'")+'"'
    if focus:
        at=next((i for i,l in enumerate(out) if l.startswith('# window ')),len(out))
        out.insert(at,'# focus: '+focus.replace(' *focused',''))
    # A dialog the text left out still counts.
    held=(data or {}).get('window') or {}
    if (held.get('sheet') or held.get('modal')) and not any(re.match(r'^# window .*(?:modal|sheet open)',l) for l in out):
        out.append('# window "'+str(held.get('title','')).replace('"',"'")+'" (modal: answer it first)')
    return '\n'.join(out)

def inward(value):
    """An ID of ours as the engine knows it, or None when it is somebody else's."""
    if not isinstance(value,str) or not ANY.match(value):return value
    mine=OWN.match(value)
    return f'e{int(mine[1])-BASE}{mine[2] or ""}' if mine else None

def foreground():
    import foreground  # which itself imports this
    return foreground
def many(step):
    try:return min(100,max(1,int(float(step.get('times',1)))))
    except (TypeError,ValueError):return 1

def unusable(step):
    """Why a step can't run behind other windows, or None."""
    if not isinstance(step,dict):return None
    if 'focus' in step or any(isinstance(step.get(k),list) for k in TARGETS):
        return 'the app stays in the background, where only control IDs, labels, menus and keys work'
    if 'app' in step:return 'each action works in one app. Name the other app in its own action'
    # One press at a time, so that each is judged by what is there when it happens.
    pushed=foreground().keys(step)
    if (len(pushed)>1 or many(step)>1) and any(k.endswith(('return','space')) or k in ('cmd+delete','cmd+shift+d') for k in pushed):
        return 'press return, space or a deleting key once, in a step of its own'
    if 'drag' in step and step['drag']==step.get('to'):return 'a drag has to end somewhere else'
    if any(inward(step[k]) is None for k in TARGETS if k in step and isinstance(step[k],str)):
        return 'unknown id. Use the IDs in this read'
    return None

def guard_for(stop,yes,steps):
    """What to stop before. A yes covers the one thing it was asked about, and only by itself."""
    if not yes or len(steps)!=1:return stop
    # A key is the whole step, whichever button it turns out to press.
    if 'key' in steps[0] or 'drag' in steps[0]:return None
    return r'(?!\s*'+re.escape(yes.partition(': ')[0].strip())+r'\s*$)(?:'+stop+')'

ALONE='Send that one step by itself to ask them.'
def wanted():
    """Not on by itself yet. FLICK_CU3=1, or a file called cu3 in ~/.flick, turns it on; FLICK_CU3=0 keeps it off."""
    said=os.environ.get('FLICK_CU3')
    return said=='1' if said else os.path.exists(os.path.expanduser('~/.flick/cu3'))

class Engine:
    """One private copy of the engine for this Flick, started by the first piece of background work."""
    def __init__(self,program,trusted=lambda:True):
        self.program=program;self.trusted=trusted;self.child=self.link=self.lines=None;self.number=0;self.broken=False
        self.folder=None;self.sending=threading.Lock();self.opener=None;self.shown={}
    def ready(self):
        if self.link:return True
        if self.broken or not os.path.isfile(self.program) or not self.trusted():return False
        self.broken=True
        self.folder=tempfile.TemporaryDirectory(prefix='flick-cu-')
        path=os.path.join(self.folder.name,'s')
        self.child=subprocess.Popen([self.program],env=dict(os.environ,CU_SOCK=path,CU_ASK='0'),stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        self.connect(path)
        return bool(self.link)
    def connect(self,path):
        end=time.monotonic()+4
        while time.monotonic()<end:
            link=socket.socket(socket.AF_UNIX)
            try:
                link.connect(path);self.link=link;self.lines=link.makefile('r',encoding='utf-8')
                self.send(dict(jsonrpc='2.0',id=0,method='initialize',params=dict(protocolVersion='2024-11-05',capabilities={},clientInfo=dict(name='Flick',version='1'))))
                if json.loads(self.lines.readline()).get('id')==0:self.broken=False;return
            except (OSError,ValueError):pass
            link.close();self.link=None
            if self.child and self.child.poll() is not None:return
            time.sleep(.02)
    def send(self,message):
        with self.sending:self.link.sendall((json.dumps(message)+'\n').encode())
    def call(self,name,args,host=None,held=lambda:False,limit=16):
        """The reply to one call. It ends early, between two steps, when the user speaks or time runs out."""
        self.number+=1;number=self.number;over=threading.Event();ended=[]
        def watch():
            end=time.monotonic()+limit
            while not over.wait(.05):
                if held() or time.monotonic()>end:
                    ended.append('held' if held() else 'late')
                    try:self.send(dict(jsonrpc='2.0',method='notifications/cancelled',params=dict(requestId=number)))
                    except OSError:pass
                    return
        try:
            self.send(dict(jsonrpc='2.0',id=number,method='tools/call',params=dict(name=name,arguments=args,_meta=dict(cu=dict(host or {},data=True)))))
            if name=='act':threading.Thread(target=watch,daemon=True).start()
            # A step that won't be interrupted either must not hold up Flick. A new engine takes over afterwards.
            self.link.settimeout(limit+3)
            while True:
                line=self.lines.readline()
                if not line:raise EOFError
                reply=json.loads(line)
                if reply.get('id')==number:break
        except TimeoutError:
            self.close()
            return dict(isError=True,content=[dict(type='text',text='The app took too long to answer, so this may not have finished. Check the current state before continuing.')]),'late'
        except (OSError,EOFError,ValueError):
            self.close();self.broken=True
            return dict(isError=True,content=[dict(type='text',text='The controls stopped. Check the current state before continuing.')]),''
        finally:over.set()
        return reply.get('result') or dict(isError=True,content=[dict(type='text',text=str((reply.get('error') or {}).get('message','failed')))]),(ended or [''])[0]
    def close(self):
        self.opener=None
        if self.link:
            try:self.link.close()
            except OSError:pass
        self.link=None
        if self.child and self.child.poll() is None:self.child.terminate()
        if self.folder:self.folder.cleanup();self.folder=None

def words(result):return '\n'.join(i.get('text','') for i in result.get('content',[]) if i.get('type')=='text')

# It says so when it never got as far as doing anything.
UNDONE=re.compile(r"(?i)unknown id|nothing labelled|no menu item|unknown key|bad step|disabled|greyed out|is not on screen any more|no window \"|no installed app|which app|"
                  r"is not a text field|element has no text|user is typing|another agent|value not settable|needs a number|needs true or false|range is |not pressed: |screen is locked")

def behind(request,*rest,**more):
    """One request for an app behind the user's. FLICK_CU3_LOG names a file to note what was asked and answered."""
    began=time.time();reply=work(request,*rest,**more);path=os.environ.get('FLICK_CU3_LOG')
    if path:
        with open(path,'a') as f:print(json.dumps(dict(ms=round((time.time()-began)*1000),asked=request['params'],answer=words(reply['result'])[:1500],failed=reply['result']['isError'])),file=f)
    return reply

def work(request,engine,windows,titles_of,change_of,stop,held=lambda:False,yes=None):
    """Do one request in an app that stays behind the user's own."""
    params=request['params'];name=params['name'];args=dict(params.get('arguments') or {});app=args.get('app')
    def answer(text,failed=False,pictures=(),meta=None):
        result=dict(content=[dict(type='text',text=text),*pictures],isError=failed)
        if meta:result['_meta']=dict(flick=meta)
        return dict(jsonrpc='2.0',id=request['id'],result=result)
    def read(extra=None):
        result,_=engine.call('state',dict(app=app,**(extra or {})))
        text=translate(words(result),result.get('structuredContent'))
        if not result.get('isError'):engine.shown[app]=text
        return result,text
    def fresh(note,menu=(),**more):
        result,text=read()
        if menu and not any(l in text for l in menu):
            # A menu that was just opened is only in the reply to the step that opened it.
            at=text.find('# window ');at=len(text) if at<0 else at
            text=text[:at]+OPEN+'\n'+'\n'.join(menu)+'\n'+text[at:];engine.shown[app]=text
        if result.get('isError'):return answer(note+'\n'+text,True,**more)
        before,after=windows.get((app,'titles')),titles_of(text);windows[app,'titles']=after
        change=change_of(before,after,before[:1]!=after[:1]) if before is not None else ''
        note='\n'.join(filter(None,(note,change)))
        return answer(note+'\nFresh state:\n'+text if note else text,**more)
    if name=='apps':
        result,_=engine.call('apps',{});return answer(words(result),bool(result.get('isError')))
    if not app:return answer('No step ran. Name the app.',True)
    if name=='open':
        file=args.get('file') or args.get('path')
        result,_=engine.call('open',dict(app=app,**(dict(file=file) if file else {})))
        text=translate(words(result),result.get('structuredContent'))
        if result.get('isError'):
            return answer('Nothing opened. '+text+' Use apps or the full application name.') if re.search(r'no installed app|no running app|which app|no file at',text) else answer(text,True)
        return fresh('')
    if name in ('state','menu'):
        extra={k:args[k] for k in ('find','menu','all','window','ocr') if args.get(k) not in (None,False)}
        if name=='menu':extra=dict(menu=args.get('menu') or args.get('path') or '')
        if args.get('read'):
            extra=dict(read=inward(args['read']))
            if extra['read'] is None:return fresh('Unknown id. Use the IDs in this read.')
            result,_=engine.call('state',dict(app=app,**extra));return answer(words(result),bool(result.get('isError')))
        result,text=read(extra)
        if not result.get('isError') and not (extra.keys()&{'find','menu'}):windows[app,'titles']=titles_of(text)
        return answer(text,bool(result.get('isError')))
    if name!='act':return answer('This is not available while Flick works in the background.',True)
    steps=args.get('steps')
    if not isinstance(steps,list) or not steps or not all(isinstance(s,dict) for s in steps):return answer('No step ran. steps must be a list of actions.',True)
    total=len(steps)
    if (app,'titles') not in windows:
        result,text=read()
        if 'the screen is locked' in text and result.get('isError'):return answer('No step ran. '+text,True)
        if not result.get('isError'):windows[app,'titles']=titles_of(text)
    # selectRow is how the other engine picks a list row. Here its text is part of the row, and a click picks it.
    steps=[dict(click=s['selectRow']) if 'selectRow' in s else s for s in steps]
    bad=next(((i,why) for i,s in enumerate(steps) if (why:=unusable(s))),None)
    run=[];whose=[]
    def row(said):
        """A row out of view is named by its first column. What stands in the others can only have been guessed."""
        return said.partition(' | ')[0] if isinstance(said,str) and ' | ' in said and said not in engine.shown.get(app,'') else said
    for i,s in enumerate(steps[:bad[0]] if bad else steps):
        s={k:row(v) if k in PRESSED else v for k,v in s.items()}
        s={k:inward(v) if k in TARGETS else v for k,v in s.items()}
        if 'key' in s and foreground().keys(s)==['return']:s['key']='return'
        # Pressing three times is three presses: the button may have become another one in between.
        copies=many(s) if foreground().pressed(s) else 1
        if copies>1:s.pop('times')
        run+=[s]*copies;whose+=[i]*copies
    ran=0;said='';pictures=[]
    opener,engine.opener=engine.opener,None
    if run:
        # A menu closes when the engine stops to ask. The yes is for its item, so it is opened again first.
        again=opener and yes and len(steps)==1 and not bad and opener[0]==steps[0]
        if again:run=[opener[1],*run]
        guard=guard_for(stop,yes,steps)
        result,ended=engine.call('act',dict(app=app,steps=run),dict(stop_before=guard) if guard else None,held)
        data=result.get('structuredContent') or {};ran=max(0,(data.get('act') or {}).get('ran',0 if result.get('isError') else len(run))-bool(again))
        done,ran=ran,whose[ran] if ran<len(whose) else len(steps[:bad[0]] if bad else steps)
        said=translate(words(result));pictures=[i for i in result.get('content',[]) if i.get('type')=='image']
        needs=data.get('needs_yes')
        if needs:
            before=run[done-1] if done else {}
            if done and ('right_click' in before or data.get('menu_open') or any(x.get('role')=='MenuItem' for x in data.get('elements') or [])):engine.opener=(steps[ran],before)
            return fresh(f'{ran} of {total} steps ran. Step {ran+1} could not run: "{needs["label"]}" needs the user to agree first. It had no effect. '+ALONE,
                         meta=dict(held=dict(step=steps[ran],label=needs['label'])))
        if result.get('isError'):
            first=said.partition('\n')[0];why=re.split(r'\) failed: ',first)[-1]
            # Stopped in the middle of a long step is not the same as stopped before one.
            if ended=='held' and why.strip()=='stopped':return fresh(f'{ran} of {total} steps ran, then the user started speaking. The rest did not run yet.')
            reason=why.strip()[:240];part=steps[ran] if ran<len(steps) else {}
            if ended or 'times' in part or not UNDONE.search(why):
                # It may have done part of it. Only a fresh look can tell.
                result,text=read()
                return answer(f'Step {ran+1} of {total} may not have finished: {reason}. Check this state before continuing. Do not repeat completed steps.\nFresh state:\n{text}',True)
            return fresh(f'{ran} of {total} steps ran. Step {ran+1} could not run: {reason}. It had no effect.')
    if bad:return fresh(f'{bad[0]} of {total} steps ran. Step {bad[0]+1} could not run: {bad[1]}. It had no effect.')
    # What the engine noticed that a read can't show, such as a row that was found by name.
    notes='\n'.join(l for l in said.split('\n') if l.startswith('note: '))
    return fresh(notes,[l[2:] for l in said.split('\n') if re.match(r'^\+ e\d+ MenuItem ',l)],pictures=pictures)
