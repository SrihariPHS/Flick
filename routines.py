"""Things Flick does by itself: every Friday, on one date, or whenever a new file arrives.

A routine whose steps are Flick's own tools runs with no model at all. It may do only what the person agreed to when
they made it: the same tools with the same arguments. Anything else waits for them.

Flick runs this file as a small program for its clock (`due`), a new file (`arrived`), and Settings (`list`, `pause`...).
"""
import json, os, re, sys, threading, time, uuid
from datetime import datetime, timedelta
import kit
from kit import tool, Ask, Done, Refused, WINDOWS

DAYS='monday tuesday wednesday thursday friday saturday sunday'.split()
LATE=12*3600 # a run missed while the computer slept still happens within this time

class Locked:
    """One writer at a time, across Flick's processes."""
    def __enter__(self):
        self.f=open(kit.data('routines.lock'),'w')
        if WINDOWS:
            import msvcrt;msvcrt.locking(self.f.fileno(),msvcrt.LK_LOCK,1)
        else:
            import fcntl;fcntl.flock(self.f,fcntl.LOCK_EX)
    def __exit__(self,*_):self.f.close()
def path():return kit.data('routines.json')
def everything():
    try:
        with open(path(),encoding='utf-8') as f:return [r for r in json.load(f) if isinstance(r,dict) and r.get('id')]
    except (OSError,ValueError,TypeError):return []
def store(rows):kit.write(path(),json.dumps(rows,ensure_ascii=False,indent=1))
def change(ident,**new):
    with Locked():
        rows=everything()
        for r in rows:
            if r['id']==ident:r.update(new)
        store(rows)

# --- When ---------------------------------------------------------------------------------------------------------

def clock(text):
    """'5pm', '17:00' or 'noon' as (hour, minute)."""
    text=text.strip().lower().replace('.',':').replace(' ','')
    if text in ('noon','midday'):return 12,0
    if text=='midnight':return 0,0
    m=re.fullmatch(r'(\d{1,2})(?::(\d\d))?(am|pm)?',text)
    if not m or not (m[2] or m[3]):raise Refused('Give a time such as 5pm or 17:00.')
    h=int(m[1]);minute=int(m[2] or 0)
    if m[3]:
        if not 1<=h<=12:raise Refused('That time does not exist.')
        h=h%12+(12 if m[3]=='pm' else 0)
    if h>23 or minute>59:raise Refused('That time does not exist.')
    return h,minute
def read_when(text):
    """What the model wrote, as one of a few exact shapes."""
    text=' '.join(str(text).strip().lower().split())
    if text in ('asked','when asked','when i ask','on request','whenever i ask','manual'):return dict(on='asked')
    m=re.fullmatch(r'(?:when(?:ever)?|if|for each|every)?\s*(?:a |any )?new (?:file|\w+ file|pdf|picture|photo|document)s? in (.+?)(?: named (.+))?',text)
    if m:
        import files
        folder=files.place(m[1]);kind=re.search(r'new (\w+)',text)[1]
        kind='' if kind=='file' else kind
        if not os.path.isdir(folder):raise Refused(f'There is no folder {files.nice(folder)}.')
        return dict(on='file',folder=folder,kind=kind,named=(m[2] or '').strip(' "“”'))
    m=re.fullmatch(r'(?:on |once |at )*(\d{4}-\d\d-\d\d)[t ]+(?:at )?(.+)',text)
    if m:
        h,n=clock(m[2])
        try:at=datetime.strptime(m[1],'%Y-%m-%d').replace(hour=h,minute=n)
        except ValueError:raise Refused('That date does not exist.')
        if at<=datetime.now():raise Refused(f'{said(dict(on="once",at=at.isoformat()))} has already passed.')
        return dict(on='once',at=at.isoformat())
    m=re.fullmatch(r'(?:every |on )?(day|daily|weekdays?|weekends?|month|(?:(?:mon|tues|wednes|thurs|fri|satur|sun)days?(?:,? (?:and )?)?)+)(?: (?:on )?(?:the )?(\d{1,2})(?:st|nd|rd|th)?)?(?:,? at)? (\S+(?: ?[ap]m)?)',text)
    if m:
        h,n=clock(m[3]);word=m[1]
        if word=='month':
            if not m[2] or not 1<=int(m[2])<=31:raise Refused('Say which day of the month, such as “every month 1 9am”.')
            return dict(on='month',day=int(m[2]),hour=h,minute=n)
        if m[2]:raise Refused('Only “every month” takes a day number.')
        days=list(range(7)) if word in ('day','daily') else [0,1,2,3,4] if word.startswith('weekday') else [5,6] if word.startswith('weekend') else [i for i,d in enumerate(DAYS) if d in word]
        return dict(on='days',days=days,hour=h,minute=n)
    raise Refused('Write when as “every friday 5pm”, “every day 8:30am”, “weekdays 9am”, “every month 1 9am”, “on 2027-01-14 9am”, “new pdf in Downloads” or “when asked”.')
def oclock(h,n):
    if h==12 and n==0:return 'noon'
    return f'{h%12 or 12}{f":{n:02}" if n else ""} {"am" if h<12 else "pm"}'
def said(w):
    """When, the way a person says it."""
    if w['on']=='asked':return 'When you ask for it'
    if w['on']=='file':
        import files
        return f'When a new {w["kind"] or "file"} arrives in {files.nice(w["folder"])}'+(f' with “{w["named"]}” in its name' if w.get('named') else '')
    if w['on']=='once':at=datetime.fromisoformat(w['at']);return f'On {at.day} {at.strftime("%B")}{at.strftime(" %Y") if at.year!=datetime.now().year else ""} at {oclock(at.hour,at.minute)}'
    if w['on']=='month':return f'On day {w["day"]} of every month at {oclock(w["hour"],w["minute"])}'
    d=w['days'];which='day' if len(d)==7 else 'weekday' if d==[0,1,2,3,4] else ' and '.join(', '.join(DAYS[i].capitalize() for i in d).rsplit(', ',1))
    return f'Every {which} at {oclock(w["hour"],w["minute"])}'
def nearest(w,now,back=False):
    """The next time after now, or the latest one up to now."""
    if w['on'] in ('file','asked'):return None
    if w['on']=='once':
        at=datetime.fromisoformat(w['at']);return at if (at<=now)==back else None
    for n in range(0,63):
        day=(now+timedelta(days=-n if back else n)).replace(hour=w['hour'],minute=w['minute'],second=0,microsecond=0)
        if (day>now) if back else (day<=now):continue
        if w['on']=='days' and day.weekday() in w['days']:return day
        if w['on']=='month':
            last=((day.replace(day=28)+timedelta(days=4)).replace(day=1)-timedelta(days=1)).day
            if day.day==min(w['day'],last):return day # the 31st is the last day of a shorter month

# --- What ---------------------------------------------------------------------------------------------------------

FILE='{file}' # stands for the file that arrived
def checked(steps):
    out=[]
    for s in steps:
        if not isinstance(s,dict) or not s.get('tool'):raise Refused('Each step needs a tool and its args.')
        name=s['tool'];entry=kit.TOOLS.get(name)
        if not entry or not entry.about:raise Refused(f'There is no tool called {name}.')
        if name.startswith(('routines.','undo','help.','me.')):raise Refused(f'{name} can’t be part of a routine.')
        out.append(dict(tool=name,args=kit.arguments(name,dict(s.get('args') or {}))))
    return out
def find(words):
    want=str(words).casefold().split();rows=[r for r in everything() if all(w in (r['name']+' '+said(r['when'])).casefold() for w in want)]
    exact=[r for r in rows if r['name'].casefold()==str(words).casefold().strip()]
    if len(exact)==1:return exact[0]
    if not rows:raise Refused('There is no routine like that. '+listing())
    if len(rows)>1:raise Refused('More than one fits: '+', '.join(r['name'] for r in rows)+'.')
    return rows[0]
def listing():
    rows=everything()
    return 'They have no routines.' if not rows else 'Routines:\n'+'\n'.join(f'{r["name"]}: {said(r["when"])}. {r["about"]}'+(' Paused.' if r.get('paused') else '')+(f' Last time ({r["last"]["day"]}): {r["last"]["said"]}' if r.get('last') else '') for r in rows)

@tool('routines.save','make a routine. when: "every friday 5pm", "weekdays 9am", "every month 1 9am", "on 2027-01-14 9am", "new pdf in Downloads" or "when asked". Then one of: '
      'steps: [{"tool","args"}] from these tools, best ("{file}" is the new file); request: words Flick carries out later; remind: words to show',effect=kit.CHANGE,says='Setting that up')
def save(job,name,when,steps=(),request='',remind=''):
    if job.private:raise Refused('Private mode is on, so nothing is saved.')
    w=read_when(when);steps=checked(steps)
    if sum(map(bool,(steps,request,remind)))!=1:raise Refused('Give exactly one of steps, request or remind.')
    if FILE in json.dumps(steps)+request and w['on']!='file':raise Refused('{file} only works for “new file in ...”.')
    name=' '.join(name.split())[:60]
    about=f'Remind you: “{remind}”' if remind else f'Do this: “{request}”' if request else ', then '.join(kit.TOOLS[s['tool']].line(s['args']) for s in steps)
    old=next((r for r in everything() if r['name'].casefold()==name.casefold()),None)
    lines=[f'{said(w)}',about]
    if steps:lines.append('It may do only this without asking, and you can undo it')
    elif request:lines.append('It still asks before it sends, deletes or pays')
    if old:lines.append(f'It replaces the “{old["name"]}” you have')
    row=dict(id=uuid.uuid4().hex,name=name,when=w,about=about+'.',steps=steps,request=request,remind=remind,made=time.time())
    def go(job):
        with Locked():store([r for r in everything() if r['name'].casefold()!=name.casefold()]+[row])
        if not any(r['id']==row['id'] for r in everything()):raise Refused('That could not be saved.')
        nxt=nearest(w,datetime.now())
        return Done(f'{"Reminder" if remind else "Routine"} set. {said(w)}'+('.' if w['on'] in ('once','file','asked') else f', starting {nxt.strftime("%A")} {nxt.day} {nxt.strftime("%B")}.')+' You can pause or remove it in Settings, Routines.')
    # A reminder only shows words, and they just asked for it.
    return go(job) if remind and not old else Ask(f'Set up “{name}”?',go,lines)
@tool('routines.list','their routines and reminders, and how each went last time',says='Checking your routines')
def show(job):return listing()
@tool('routines.change','pause, resume, remove or run one of their routines now. do: pause|resume|remove|run',effect=kit.CHANGE,says='Changing your routine')
def alter(job,name,do):
    r=find(name)
    if do=='remove':
        with Locked():store([x for x in everything() if x['id']!=r['id']])
        return Done(f'Removed “{r["name"]}”.')
    if do in ('pause','resume'):
        change(r['id'],paused=do=='pause',**({} if do=='pause' else dict(claimed=time.time())))
        return Done(f'“{r["name"]}” is {"paused" if do=="pause" else "on again"}.')
    if do=='run':
        if r['request']:return 'Carry this out now: '+r['request']
        if r['when']['on']=='file' and FILE in json.dumps(r['steps']):raise Refused('That one needs a new file to work on.')
        return perform(r,job)
    raise Refused('do is pause, resume, remove or run.')

# --- Running ------------------------------------------------------------------------------------------------------

def swap(value,file):
    if isinstance(value,str):return value.replace(FILE,file)
    if isinstance(value,list):return [swap(v,file) for v in value]
    if isinstance(value,dict):return {k:swap(v,file) for k,v in value.items()}
    return value
def perform(r,job,file=''):
    """Carry out the saved steps. The person's Allow when they made it covers these exact steps and nothing more."""
    if r['remind']:return Done(r['remind'])
    done=[]
    for s in r['steps']:
        reply=kit.call(s['tool'],swap(s['args'],file),job)
        if reply.ask:
            # Throwing things away is always looked at first.
            if s['tool'] in ('files.trash','files.clear_copies') or s['tool'].startswith('mend.'):raise Refused(f'{reply.ask.question} It needs your OK, so it is waiting. Say “run {r["name"]}”.')
            try:reply=kit.settle(reply.ask.go(job),job,True)
            except BaseException as problem:reply=kit.trouble(problem,job)
        if not reply.ok:raise Refused((' '.join(done)+' ' if done else '')+reply.text)
        done.append(reply.done or reply.text.split('\n')[0][:200])
    return Done(' '.join(done))
def claim(now=None):
    """The routines that should run now, each taken once however many times this is asked."""
    now=now or datetime.now();out=[]
    with Locked():
        rows=everything();left=[]
        for r in rows:
            slot=None if r.get('paused') else nearest(r['when'],now,back=True)
            if slot and slot.timestamp()>max(r['made'],r.get('claimed') or 0):
                r['claimed']=slot.timestamp()
                if now.timestamp()-slot.timestamp()<=LATE or r['remind']:out.append(dict(r,late=now.timestamp()-slot.timestamp()>900))
                else:r['last']=dict(day=now.strftime('%Y-%m-%d'),said='Missed, because this computer was asleep or off.',ok=False)
            left.append(r)
        if out or left!=everything():store(left)
    return out
def arrived(folder,names):
    """Match new files in a watched folder with the routines waiting for them. Each file counts once."""
    import files
    out=[]
    with Locked():
        rows=everything()
        for r in rows:
            w=r['when']
            if r.get('paused') or w['on']!='file' or os.path.normcase(w['folder'])!=os.path.normcase(folder):continue
            for name in names:
                p=os.path.join(folder,name)
                try:info=os.stat(p)
                except OSError:continue
                key=f'{info.st_ino}:{info.st_size}' if info.st_ino else p
                if files.movable(p) or not os.path.isfile(p) or info.st_size==0 or key in r.get('seen',[]) or info.st_ctime<r['made']:continue
                if not files.kind_named(w['kind'])(name) or w.get('named') and files.plain(w['named']) not in files.plain(name):continue
                r['seen']=(r.get('seen',[])+[key])[-400:];out.append(dict(r,file=p))
        if out:store(rows)
    return out
def finish(r,ok,words):
    """What happened, for the list and for the person."""
    if r['when']['on']=='once':
        with Locked():store([x for x in everything() if x['id']!=r['id']])
    else:change(r['id'],last=dict(day=datetime.now().strftime('%Y-%m-%d'),said=words[:300],ok=ok))
    return dict(id=r['id'],name=r['name'],ok=ok,said=words,remind=bool(r['remind']),request=swap(r['request'],r.get('file','')))
def run(rows):
    out=[]
    for r in rows:
        if r['request']:out.append(finish(r,True,'Started.'));continue
        try:out.append(finish(r,True,perform(r,kit.Job(),r.get('file','')).text))
        except (Refused,OSError) as no:out.append(finish(r,False,str(no)))
    return out
def ahead(now=None):
    """When to look again, and which folders to watch."""
    now=now or datetime.now();rows=[r for r in everything() if not r.get('paused')];times=[t.timestamp() for t in (nearest(r['when'],now) for r in rows) if t]
    return dict(next=min(times) if times else None,folders=sorted({r['when']['folder'] for r in rows if r['when']['on']=='file'}))

def main(args):
    kit.load();ran=[];do=args[0] if args else 'list'
    if do=='due':ran=run(claim())
    elif do=='arrived':ran=run(arrived(args[1],json.load(sys.stdin)))
    elif do in ('pause','resume','remove'):
        r=next((r for r in everything() if r['id']==args[1]),None)
        if r and do=='remove':
            with Locked():store([x for x in everything() if x['id']!=r['id']])
        elif r:change(r['id'],paused=do=='pause',**({} if do=='pause' else dict(claimed=time.time())))
    return dict(ran=ran,routines=[dict(id=r['id'],name=r['name'],when=said(r['when']),about=r['about'],paused=bool(r.get('paused')),last=(r.get('last') or {}).get('said',''),trouble=(r.get('last') or {}).get('ok') is False) for r in everything()],**ahead())
if __name__=='__main__':
    import routines # the tools register on the module of this name, so use that one
    sys.stdout.write(json.dumps(routines.main(sys.argv[1:]),ensure_ascii=False))
