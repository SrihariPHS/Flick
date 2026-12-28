"""What Flick can do on this computer without driving an app.

One registry, shared by every lane. A model asks for an ability with `use`; Flick runs it off the main
loop, so the person can keep talking, and gives back plain text.

A tool looks like this:

    @tool('files.find', 'find files by words, kind, date or size', says='Looking for files')
    def find(job, words='', folder=''): ...

It returns one of:
- text, for the model to read;
- Done(text), when the work is finished and the tool checked it itself. The text is what the person reads;
- Ask(question, lines, go), when the person has to agree first. `go(job)` runs only after Allow.

`job.tell(...)` is the line the person sees while it works. `job.undo(...)` records how to take a change back.
"""
import inspect, json, os, re, sys, threading, traceback
from dataclasses import dataclass, field

READ,CHANGE,ASK='read','change','ask'
WINDOWS=sys.platform=='win32'
LIMIT=9000 # characters of a result the model gets to read

def home():return os.environ.get('FLICK_HOME_FOLDER') or os.path.expanduser('~')
def data(*parts):
    """A place in Flick's own folder, which only this person can open."""
    base=os.environ.get('FLICK_DATA') or (os.path.join(os.environ.get('LOCALAPPDATA') or home(),'Flick','data') if WINDOWS else os.path.join(home(),'Library/Application Support/Flick'))
    path=os.path.join(base,*parts)
    os.makedirs(os.path.dirname(path) if parts else path,mode=0o700,exist_ok=True)
    return path
def write(path,text):
    """Replace a private file in one go, so a crash leaves the old one or the new one."""
    part=f'{path}.{os.getpid()}.{threading.get_ident()}.part'
    with open(os.open(part,os.O_WRONLY|os.O_CREAT|os.O_TRUNC,0o600),'w',encoding='utf-8') as f:
        f.write(text);f.flush();os.fsync(f.fileno())
    os.replace(part,path)

class Locked:
    """One writer at a time for a private file, across Flick's processes."""
    def __init__(self,name):self.name=name
    def __enter__(self):
        self.f=open(data(self.name+'.lock'),'w')
        if WINDOWS:
            import msvcrt;msvcrt.locking(self.f.fileno(),msvcrt.LK_LOCK,1)
        else:
            import fcntl;fcntl.flock(self.f,fcntl.LOCK_EX)
    def __exit__(self,*_):self.f.close()

class Refused(Exception):
    """Something the person or the model can put right. The message says what, in plain words."""

@dataclass
class Done:
    text:str            # what the person reads
    facts:str=''        # what else the model may need
    aside:bool=False    # nothing was changed worth reporting, such as a page opened, so the model's own words may stand
    over:bool=False     # these words are the whole reply: the next move is the person's
    options:object=None # things to pick from, shown as cards: dict(title, items=[dict(name, price, note, url)])

@dataclass
class Ask:
    question:str
    go:object=None
    lines:list=field(default_factory=list) # what exactly would happen, a few short lines

@dataclass
class Tool:
    name:str
    about:str
    run:object
    effect:object
    says:object
    asks:object
    def kind(self,args):
        kind=self.effect(args) if callable(self.effect) else self.effect
        return kind if kind in (READ,CHANGE,ASK) else ASK
    def line(self,args):
        """What the person sees as it starts."""
        try:return (self.says(args) if callable(self.says) else self.says) or 'Working on it'
        except Exception:return 'Working on it'

TOOLS={}
def tool(name,about,effect=READ,says='',asks=None):
    def add(run):
        TOOLS[name]=Tool(name,about,run,effect,says,asks)
        return run
    return add

class Job:
    """One use of a tool, from the tool's side."""
    def __init__(self,tell=lambda line:None,stopped=lambda:False,private=False,words='',app=None,request=''):
        # The words can be the same twice. `request` says which time it is.
        self.request=request or words;self._app=app;self._tell=tell;self._stopped=stopped;self.private=private;self.words=words;self.said='';self.undoable='';self.undo_id='';self.agreed=False;self.proof={}
    def tell(self,line):
        line=' '.join(str(line).split())[:120]
        if line and line!=self.said:self.said=line;self._tell(line)
    def app(self,do,**q):
        """Ask the app itself, for what it owns. Without the app there is no answer."""
        return self._app(dict(q,do=do)) if self._app else dict(ok=False,said='Open Flick for that.')
    def stopped(self):return self._stopped()
    def check(self):
        if self.stopped():raise Stopped()
    def undo(self,title,tool,args):
        """Record how to take back what is about to happen. Call this first, so a crash half way can be undone too."""
        import journal
        self.undoable=title
        self.undo_id=journal.add(title,tool,args,self.private)
        return self.undo_id
    def made(self,file):
        """A new file or folder is in its place. Only what was recorded like this can be taken away again."""
        import journal
        journal.made(self.undo_id,file)

class Stopped(Exception):pass

def parameters(run):return [p for p in list(inspect.signature(run).parameters.values())[1:] if p.kind!=p.VAR_KEYWORD]

def arguments(name,text):
    """What the model wrote as the tool's arguments: a JSON object, or a bare value for the first one."""
    entry=TOOLS.get(name)
    if not entry:raise Refused(f'There is no tool called {name}. The tools are: '+', '.join(n for n,t in TOOLS.items() if t.about))
    known=parameters(entry.run);open_ended=any(p.kind==p.VAR_KEYWORD for p in inspect.signature(entry.run).parameters.values())
    if isinstance(text,dict):args=text
    else:
        text=(text or '').strip()
        try:args=json.loads(text) if text[:1] in ('{','[') else None
        except ValueError:raise Refused(f'The arguments for {name} were not valid JSON.')
        if not isinstance(args,dict):
            if args is None and not text:args={}
            elif known:args={known[0].name:args if args is not None else text}
            else:args={}
    names={p.name:p for p in known}
    extra=[k for k in args if k not in names]
    if extra and not open_ended:raise Refused(f'{name} does not take {", ".join(map(str,extra))}. It takes: {", ".join(names) or "nothing"}.')
    missing=[p.name for p in known if p.default is p.empty and args.get(p.name) in (None,'')]
    if missing:raise Refused(f'{name} needs {", ".join(missing)}.')
    for key,p in names.items():
        # Models write numbers and lists as text now and then.
        if key not in args or p.default is p.empty:continue
        value=args[key]
        if value is None:args[key]=p.default
        elif isinstance(p.default,bool):args[key]=value if isinstance(value,bool) else str(value).strip().lower() in ('1','true','yes','on')
        elif isinstance(p.default,int) and not isinstance(value,(int,float)):
            number=re.search(r'-?\d+',str(value))
            if not number:raise Refused(f'{key} should be a number.')
            args[key]=int(number[0])
        elif isinstance(p.default,(list,tuple)) and not isinstance(value,(list,tuple)):args[key]=[value] if value!='' else []
        elif isinstance(p.default,str) and not isinstance(value,str):args[key]=json.dumps(value,ensure_ascii=False) if isinstance(value,(dict,list)) else str(value)
    return args

@dataclass
class Reply:
    text:str
    ok:bool=True
    done:str=''         # finished, and this is what to tell the person
    ask:object=None
    undoable:str=''     # what Undo would take back
    detail:str=''       # the saved detail these words of theirs were about, so no model hears them
    undo_id:str=''      # and which change that is: another Flick may have made one since
    changed:bool=False
    aside:bool=False
    over:bool=False
    options:object=None

def call(name,args,job):
    """Run one tool. It never raises: a problem comes back as words."""
    return marked(run(name,args,job),job)
def marked(reply,job):
    if reply.undoable:
        reply.undo_id=job.undo_id
    return reply
def run(name,args,job):
    try:
        if name in TOOLS and not TOOLS[name].about:raise Refused(f'{name} only runs as part of undo.')
        args=arguments(name,args);entry=TOOLS[name];kind=entry.kind(args)
        if kind==ASK:
            question=entry.asks(args) if callable(entry.asks) else entry.asks or entry.line(args)+'?'
            return Reply('',ask=Ask(question,lambda job:entry.run(job,**args)),changed=True)
        job.tell(entry.line(args))
        return settle(entry.run(job,**args),job,kind!=READ)
    except BaseException as problem:return trouble(problem,job)

def settle(value,job,changed):
    if isinstance(value,Ask):return Reply('',ask=value,changed=True)
    if isinstance(value,Done):return Reply(clip(value.text+('\n'+value.facts if value.facts else '')),done=value.text,aside=value.aside,over=value.over,options=value.options,undoable=job.undoable,changed=changed or bool(job.undoable))
    return Reply(clip(value if isinstance(value,str) else json.dumps(value,ensure_ascii=False)),undoable=job.undoable,changed=changed or bool(job.undoable))

def trouble(problem,job):
    if isinstance(problem,Stopped):return Reply('Stopped before it finished.'+(' What was already done can be undone.' if job.undoable else ''),ok=False,undoable=job.undoable)
    if isinstance(problem,Refused):return Reply(str(problem),ok=False,undoable=job.undoable)
    if isinstance(problem,PermissionError):
        where=os.path.basename(str(problem.filename or '').rstrip('/')) or 'that folder'
        return Reply(f'This computer does not let Flick open {where} yet. '+('In System Settings, Privacy & Security, Files & Folders, turn on Flick for it.' if not WINDOWS else 'Check who may open it.')+' Nothing was changed there.',ok=False,undoable=job.undoable)
    if isinstance(problem,FileNotFoundError):return Reply(f'{problem.filename or "That"} is not there.',ok=False,undoable=job.undoable)
    if isinstance(problem,(KeyboardInterrupt,SystemExit)):raise problem
    if os.environ.get('FLICK_DEBUG'):traceback.print_exc()
    return Reply(f'That did not work: {type(problem).__name__}: {problem}'[:400],ok=False,undoable=job.undoable)

def clip(text,limit=LIMIT):
    if len(text)<=limit:return text
    return text[:limit*2//3]+f'\n[... {len(text)-limit} characters left out. Narrow the request to see them ...]\n'+text[-limit//3:]

def menu():
    """Every ability in a line, for the prompt. `*` changes something."""
    out=[]
    for entry in TOOLS.values():
        if not entry.about:continue # only Undo uses these
        names=', '.join(p.name+('' if p.default is p.empty else '?') for p in parameters(entry.run))
        out.append(f'{entry.name}{"" if entry.effect==READ else "*"}({names}) {entry.about}')
    return '\n'.join(out)

class Crew:
    """Runs tools beside the main loop. Reads that arrive together run together."""
    def __init__(self,post,private=lambda:False,app=None):
        self.app=app;self.post=post;self.private=private;self.ticket=0;self.stop=threading.Event()
    def job(self,ticket,stop,words):
        return Job(lambda line:self.post(dict(ticket=ticket,tell=line)),stop.is_set,self.private(),words,self.app)
    def alive(self,ticket,jobs,over):
        """Say again what is still going on, so a long job isn't taken for a lost one. Not for ever: a tool can hang."""
        for _ in range(60):
            if over.wait(12):return
            line=next((j.said for j in jobs if j and j.said),'')
            if line:self.post(dict(ticket=ticket,tell=line))
    def start(self,calls,words=''):
        """Begin `[(name, args), ...]`. One message with every reply follows, in the same order."""
        self.cancel();self.ticket+=1;ticket=self.ticket;stop=self.stop=threading.Event();replies=[None]*len(calls);jobs=[self.job(ticket,stop,words) for _ in calls];over=threading.Event()
        def one(i):replies[i]=call(*calls[i],jobs[i])
        def all_():
            threading.Thread(target=self.alive,args=(ticket,jobs,over),daemon=True).start()
            threads=[threading.Thread(target=one,args=(i,),daemon=True) for i in range(1,len(calls))]
            for t in threads:t.start()
            one(0)
            for t in threads:t.join()
            over.set();self.post(dict(ticket=ticket,replies=replies))
        threading.Thread(target=all_,daemon=True).start()
        return ticket
    def go(self,ask,words=''):
        """The person agreed to this one."""
        self.cancel();self.ticket+=1;ticket=self.ticket;stop=self.stop=threading.Event()
        def run():
            job=self.job(ticket,stop,words);over=threading.Event()
            threading.Thread(target=self.alive,args=(ticket,[job],over),daemon=True).start()
            try:reply=settle(ask.go(job),job,True)
            except BaseException as problem:reply=trouble(problem,job)
            over.set();self.post(dict(ticket=ticket,replies=[marked(reply,job)]))
        threading.Thread(target=run,daemon=True).start()
        return ticket
    def cancel(self):
        """Stop what is running. Its reply no longer counts."""
        self.stop.set();self.ticket+=1

def load():
    """Bring in every ability that is installed. One that is missing or broken never stops the others."""
    import importlib
    for name in ('files','papers','person','memory','taught','mend','coach','escalate','watch','web','weather',*(() if WINDOWS else ('later','make','switches'))):
        try:importlib.import_module(name)
        except ModuleNotFoundError as gone:
            if gone.name!=name:print(f'{name}: {gone}',file=sys.stderr)
        except Exception:traceback.print_exc()
    return TOOLS

# --- Undo ---------------------------------------------------------------------------------------------------------

@tool('undo','take back the last change Flick made to files or settings. which: words from it, if not the last',effect=CHANGE,says='Putting it back')
def undo(job,which=''):
    import journal
    entry=journal.last(which)
    if not entry and re.fullmatch(r'[0-9a-f]{32}',which):raise Refused('That was already put back.')
    if not entry:raise Refused('There is nothing Flick can undo'+(f' that matches “{which}”.' if which else '.')+' In an app, use its own Undo, cmd+z.')
    back=TOOLS.get(entry['tool'])
    if not back:raise Refused('Flick no longer knows how to undo that.')
    job.proof=journal.proof(entry['id']);entry['args'].pop('looks',None)
    result=back.run(job,**entry['args'])
    journal.settle(entry['id'])
    job.undoable=''
    return result if isinstance(result,Done) else Done('Put back: '+entry['title']+'.',str(result or ''))
