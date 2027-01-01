"""Work with cu-core 3, whose replies are turned into the text Flick's safety checks read.

It runs a whole batch in one go, waits for what a step brings up, and stops by itself before a button that needs the
user's yes, however that button is reached. Flick's first engine still draws, along a path with the real pointer, takes
the pictures, and does everything when this one is switched off.
"""
import json, math, os, re, socket, subprocess, threading, time

# Both engines number controls from e1. An ID kept from the other one must never press anything, so these are apart.
BASE=70000
OWN=re.compile(r'^e(7\d{4,})(c\d+)?$')
PRESSED=('click','double_click','right_click','select','scroll_to')
ANY=re.compile(r'^e\d+(?:c\d+)?$')
TARGETS=('click','double_click','right_click','hover','drag','to','set','into','in','replace','select','scroll','scroll_to','expect','expect_gone')
LINE=re.compile(r'^((?:[+~-] )?)(\s*)e(\d+)((?:c\d+)?) (\w+)(.*)$')
BARE=re.compile(r'^((?:- )?)Text (".*)$')
MARK=re.compile(r'^(.*"|(?:\[[^\]]*\])?) (on|off|mixed)((?: \*?\(?\w[^"]*)?)$')

# A slider rests between two pixels: 5.01397 on a scale to 100 is 5 to anybody.
SLIDER=re.compile(r'( Slider [^\n]*? = ")(-?\d+\.\d+)(" \[(-?[\d.]+)\.\.(-?[\d.]+)\])')
def plainly(m):
    wide=abs(float(m[5])-float(m[4]))
    if not wide:return m[0]
    places=max(0,1-math.floor(math.log10(wide/10)));value=f'{float(m[2]):.{places}f}'
    return m[1]+(value.rstrip('0').rstrip('.') if '.' in value else value)+m[3]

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
        # Places in a picture that was not taken. Said here, they are taken for places on the screen.
        line=SLIDER.sub(plainly,line)
        if line.startswith('# part of this window has no elements'):line=re.sub(r' within \[[^\]]*\] to \[[^\]]*\]','',line)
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

def closes(step):
    """A step that may leave a window the user had open in its place. What was meant for the closed one stops there."""
    if not isinstance(step,dict):return False
    said=str(step.get('menu') or foreground().pressed(step) or '')
    return bool(set(foreground().keys(step))&{'cmd+w','cmd+q','cmd+shift+w'} or 'quit' in step or re.search(r'(?i)(?:^|> *)(?:close|quit)\b',said))

def unusable(step,front=False):
    """Why a step can't run, or None."""
    if not isinstance(step,dict):return None
    if not front and ('focus' in step or any(isinstance(step.get(k),list) for k in TARGETS)):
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
    """What to stop before. A yes covers the one press it was asked about, and only by itself."""
    if not yes or len(steps)!=1:return dict(stop_before=stop)
    # A key is the whole step, whichever button it turns out to press.
    if 'key' in steps[0] or 'drag' in steps[0]:return {}
    # So is text with a line end, when that is the one thing in it that presses anything.
    if re.fullmatch(r'[^\r\n\t]*(?:\r\n|\r|\n)',str(steps[0].get('type') or '')):return {}
    # An agreeing button is asked about with its question after a colon, "Replace: “plan.txt” exists". Any other name may have a colon of its own.
    name=yes.partition(': ')[0].strip()
    return dict(stop_before=stop,allow=[name if foreground().AGREE.match(name) else yes.strip()])

# What the model reads about acting. Spots are points of the screen, and only while Flick works in front.
ACT="""Run steps on an app in order and return its state afterwards; that is your check. Batch every step you can predict. A target is an id, a label (found when its step runs, so it may appear during the batch), or [x,y] on the screen. Steps:
{click:T} (+times:n, mods:"cmd" or "shift" to choose several rows) {double_click:T} {right_click:T} {hover:T} {drag:T,to:T}
{set:T,value:V} text field (replaces all), checkbox (true/false), popup (option name), slider (number), date or time (2027-03-14, 14:30), file or table row (renames it)
Save or Export panel: {key:"cmd+s"},{set:"Save As:",value:"/full/folder/name"},{click:"Save"} picks the folder too
{type:"text"} at the caret (+into:T) {key:"cmd+s"} {replace:T,find,with} edit part of a text (+all:true every place) {select:T,find:"words"} select them, to format or copy
{menu:"Format > Bold"} {scroll:T,dy:-10} {scroll:T,to:"bottom"} {scroll_to:T} {drag:[[x,y],[x,y],...]} draw along a path
{wait_for:"text"} {wait_gone:"text"} (+timeout seconds, default 5) {window:"title"} switch window
Pick a list row by clicking its id or its first column, also when it is not listed. Press return, space or a deleting key once, in a step of its own."""
ALONE='Send that one step by itself to ask them.'
def wanted():
    """FLICK_CU3=0, or a file called cu3-off in ~/.flick, goes back to Flick's first engine."""
    said=os.environ.get('FLICK_CU3')
    return said!='0' if said else not os.path.exists(os.path.expanduser('~/.flick/cu3-off'))
def everywhere():
    """FLICK_CU3=behind keeps it to work behind the user's windows."""
    return os.environ.get('FLICK_CU3')!='behind'

class Engine:
    """One private copy of the engine for this Flick, started along with it."""
    def __init__(self,program,trusted=lambda:True):
        self.program=program;self.trusted=trusted;self.child=self.link=self.lines=None;self.number=0;self.broken=False
        self.sending=threading.Lock();self.opener=None;self.shown={};self.starting=threading.RLock()
    def ready(self):
        with self.starting:return bool(self.link) or self.start()
    def start(self):
        if self.broken or not os.path.isfile(self.program) or not self.trusted():return False
        self.broken=True
        # A connected pair rather than a path: nothing else on this Mac can reach the permission this process has.
        ours,theirs=socket.socketpair()
        with theirs:
            self.child=subprocess.Popen([self.program],env=dict(os.environ,CU_FD=str(theirs.fileno()),CU_ASK='0'),pass_fds=[theirs.fileno()],stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        self.attach(ours)
        return bool(self.link)
    def attach(self,link):
        self.link=link;self.lines=link.makefile('r',encoding='utf-8');link.settimeout(4)
        try:
            self.send(dict(jsonrpc='2.0',id=0,method='initialize',params=dict(protocolVersion='2024-11-05',capabilities={},clientInfo=dict(name='Flick',version='1'))))
            if json.loads(self.lines.readline()).get('id')==0:self.broken=False;return
        except (OSError,ValueError):pass
        self.close()
    def send(self,message):
        with self.sending:self.link.sendall((json.dumps(message)+'\n').encode())
    def call(self,name,args,host=None,held=lambda:False,limit=16):
        """The reply to one call. FLICK_CU3_LOG names a file to note what was asked and answered."""
        began=time.time();out=self.ask(name,args,host,held,limit);path=os.environ.get('FLICK_CU3_LOG')
        if path:
            with open(path,'a') as f:print(json.dumps(dict(at=round(began,3),ms=round((time.time()-began)*1000),asked=dict(name=name,arguments=args),answer=words(out[0])[:1500],failed=bool(out[0].get('isError')))),file=f)
        return out
    def ask(self,name,args,host,held,limit):
        """It ends early, between two steps, when the user speaks or time runs out."""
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
        except socket.timeout:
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

def words(result):return '\n'.join(i.get('text','') for i in result.get('content',[]) if i.get('type')=='text')

# It says so when it never got as far as doing anything.
UNDONE=re.compile(r"(?i)unknown id|\" fits \d+ things|nothing labelled|no menu item|unknown key|bad step|disabled|greyed out|is not on screen any more|no window \"|no installed app|which app|"
                  r"is not a text field|element has no text|user is typing|another agent|value not settable|needs a number|needs true or false|range is |not pressed: |screen is locked")

def perform(engine,app,steps,stop,held=lambda:False,yes=None,front=False):
    """Run steps in one go. Says how many ran and how it ended: done, held, needs, undone, unsure or lost."""
    # selectRow is how the first engine picks a list row. Here its text is part of the row, and a click picks it.
    steps=[dict(click=s['selectRow']) if 'selectRow' in s else s for s in steps]
    bad=next(((i,why) for i,s in enumerate(steps) if (why:=unusable(s,front))),None)
    run=[];whose=[]
    def row(said):
        """A row out of view is named by its first column. What stands in the others can only have been guessed."""
        return said.partition(' | ')[0] if isinstance(said,str) and ' | ' in said and said not in engine.shown.get(app,'') else said
    for i,s in enumerate(steps[:bad[0]] if bad else steps):
        s={k:row(v) if k in PRESSED else v for k,v in s.items()}
        s={k:inward(v) if k in TARGETS else v for k,v in s.items()}
        # The live lane counts in points and down is up in numbers. The engine turns a wheel: lines of ten points, down below nought.
        if s.pop('points',False):s['dy']=-(round(s['dy']/40) or (s['dy']>0)-(s['dy']<0))
        if 'key' in s and foreground().keys(s)==['return']:s['key']='return'
        if front and 'focus' in s:s=dict(wait=1)
        # Pressing three times is three presses: the button may have become another one in between.
        copies=many(s) if foreground().pressed(s) else 1
        if copies>1:s.pop('times')
        run+=[s]*copies;whose+=[i]*copies
    did=dict(kind='done',ran=len(steps[:bad[0]] if bad else steps),why='',notes='',menu=[],pictures=[],held=None)
    opener,engine.opener=engine.opener,None
    if run:
        # A menu closes when the engine stops to ask. The yes is for its item, so it is opened again first.
        again=opener and yes and len(steps)==1 and not bad and opener[0]==steps[0]
        if again:run=[opener[1],*run]
        host=guard_for(stop,yes,steps)
        # A yes counts for the first step only, which is now the one that opens the menu.
        if again and 'allow' in host:host=dict(stop_before=r'(?!\s*'+re.escape(host['allow'][0])+r'\s*$)(?:'+stop+')')
        result,ended=engine.call('act',dict(app=app,steps=run),dict(host,front=front),held)
        data=result.get('structuredContent') or {}
        done=max(0,(data.get('act') or {}).get('ran',0 if result.get('isError') else len(run))-bool(again))
        did['ran']=ran=whose[done] if done<len(whose) else did['ran']
        at=steps[min(ran,len(steps)-1)]
        said=translate(words(result))
        did.update(pictures=[i for i in result.get('content',[]) if i.get('type')=='image'],
                   # What the engine noticed that a read can't show, such as a row that was found by name.
                   notes='\n'.join(l for l in said.split('\n') if l.startswith('note: ')),
                   # A menu that was just opened is only in the reply to the step that opened it.
                   menu=[l[2:] for l in said.split('\n') if re.match(r'^\+ e\d+ MenuItem ',l)])
        needs=data.get('needs_yes')
        if needs:
            before=run[done-1] if done else {}
            if done and ('right_click' in before or data.get('menu_open') or any(x.get('role')=='MenuItem' for x in data.get('elements') or [])):engine.opener=(at,before)
            return dict(did,kind='needs',menu=[],held=dict(step=at,label=needs['label']))
        if result.get('isError'):
            why=re.split(r'\) failed: ',said.partition('\n')[0])[-1].strip();part=at
            # Stopped in the middle of a long step is not the same as stopped before one.
            if ended=='held' and why=='stopped':return dict(did,kind='held')
            if why=='the app is not in front any more':return dict(did,kind='lost')
            return dict(did,kind='unsure' if ended or 'times' in part or not UNDONE.search(why) else 'undone',why=why[:240])
    return dict(did,kind='undone',why=bad[1]) if bad else did

def tell(did,total,before=0):
    """What to say about how it ended, in the words the rest of Flick looks for."""
    ran=before+did['ran']
    return dict(done=did['notes'],
        held=f'{ran} of {total} steps ran, then the user started speaking. The rest did not run yet.',
        needs=f'{ran} of {total} steps ran. Step {ran+1} could not run: "{(did["held"] or {}).get("label")}" needs the user to agree first. It had no effect. '+ALONE,
        undone=f'{ran} of {total} steps ran. Step {ran+1} could not run: {did["why"]}. It had no effect.',
        unsure=f'Step {ran+1} of {total} may not have finished: {did["why"]}. Check this state before continuing. Do not repeat completed steps.',
        lost=f'{ran} of {total} steps ran, then the window changed. The rest did not run. Continue from this state.')[did['kind']]

def with_menu(text,menu):
    if not menu or any(l in text for l in menu):return text
    at=text.find('# window ');at=len(text) if at<0 else at
    return text[:at]+OPEN+'\n'+'\n'.join(menu)+'\n'+text[at:]

def behind(request,engine,windows,titles_of,change_of,stop,held=lambda:False,yes=None,front=False):
    """Everything but front acts, which foreground.dispatch puts together: reading and opening anywhere, acting behind."""
    params=request['params'];name=params['name'];args=dict(params.get('arguments') or {});app=args.get('app')
    def answer(text,failed=False,pictures=(),meta=None):
        result=dict(content=[dict(type='text',text=text),*pictures],isError=failed)
        if meta:result['_meta']=dict(flick=meta)
        return dict(jsonrpc='2.0',id=request['id'],result=result)
    def read(extra=None):
        result,_=engine.call('state',dict(app=app,**(extra or {})),dict(front=front))
        text=translate(words(result),result.get('structuredContent'))
        if not result.get('isError'):engine.shown[app]=text
        return result,text
    def fresh(note,menu=(),failed=False,**more):
        result,text=read()
        if result.get('isError'):return answer(note+'\n'+text,True,**more)
        text=engine.shown[app]=with_menu(text,menu)
        before,after=windows.get((app,'titles')),titles_of(text);windows[app,'titles']=after
        change=change_of(before,after,before[:1]!=after[:1]) if before is not None else ''
        note='\n'.join(filter(None,(note,change)))
        return answer(note+'\nFresh state:\n'+text if note else text,failed,**more)
    if name=='apps':
        result,_=engine.call('apps',{});return answer(words(result),bool(result.get('isError')))
    if not app:return answer('No step ran. Name the app.',True)
    if name=='open':
        file=args.get('file') or args.get('path')
        result,_=engine.call('open',dict(app=app,**(dict(file=file) if file else {})),dict(front=front))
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
    if (app,'titles') not in windows:
        result,text=read()
        if 'the screen is locked' in text and result.get('isError'):return answer('No step ran. '+text,True)
        if not result.get('isError'):windows[app,'titles']=titles_of(text)
    total=len(steps);i=0;notes=[]
    while True:
        j=next((k+1 for k in range(i,total) if closes(steps[k])),total)
        did=perform(engine,app,steps[i:j],stop,held,yes)
        if did['kind']!='done' or j>=total:break
        notes.append(did['notes']);i=j
        result,text=read()
        if not result.get('isError') and titles_of(text)!=windows.get((app,'titles')):return fresh(f'{i} of {total} steps ran, then the window changed. The rest did not run. Continue from this state.')
        if held():return fresh(f'{i} of {total} steps ran, then the user started speaking. The rest did not run yet.')
    return fresh('\n'.join(filter(None,(*notes,tell(did,total,i)))),did['menu'],did['kind']=='unsure',pictures=did['pictures'],meta=dict(held=did['held']) if did['held'] else None)

def ask_flick(engine,name,args):
    """The host's own questions about the screen, with IDs as Flick knows them."""
    args=dict(args)
    if 'id' in args:
        args['id']=inward(args['id'])
        if args['id'] is None:return ''
    result,_=engine.call(name,args,limit=4)
    if result.get('isError'):return ''
    return re.sub(r'(?m)^control: (e\d.*)$',lambda m:'control: '+outward(m[1]),words(result))
