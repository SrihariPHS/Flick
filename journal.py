"""What Flick changed, and how to take it back.

An entry is written before the change starts. If Flick stops half way, the entry is still there, and the tool that
undoes it looks at what really happened instead of trusting the plan.
"""
import json, os, re, time, uuid
import kit

KEEP=50
def path():return kit.data('undo.json')
def entries():
    try:
        with open(path(),encoding='utf-8') as f:found=json.load(f)
        return [e for e in found if isinstance(e,dict) and {'id','title','tool','args'}<=set(e)]
    except (OSError,ValueError,TypeError):return []
def shelf():
    """Where what was made for each change is written down, a file for each."""
    folder=kit.data('undo-made');os.makedirs(folder,mode=0o700,exist_ok=True);return folder
def owner():
    """Whose private change it is: this Flick's, in the app that is running now."""
    return f"{os.environ.get('FLICK_APP','')}:{os.environ.get('FLICK_PILL','')}"
def keep(found):
    """With the lock held. What was made for an entry that is gone goes with it."""
    kit.write(path(),json.dumps(found,ensure_ascii=False));known={e['id'] for e in found}
    for name in os.listdir(shelf()):
        if name not in known:
            try:os.unlink(kit.data('undo-made',name))
            except OSError:pass
def add(title,tool,args,private=False):
    entry=dict(id=uuid.uuid4().hex,title=title,tool=tool,args=args,at=time.time(),**(dict(private=owner()) if private else {}))
    with kit.Locked('undo'):keep((entries()+[entry])[-KEEP:])
    return entry['id']
def made(ident,file):
    """Flick has just put this file or folder there, and this is how it looks. Nothing without such a line is ever taken
    away again: a name in a plan says nothing about who made what has that name now."""
    import files
    if not re.fullmatch(r'[0-9a-f]{32}',ident or ''):return
    try:
        row=json.dumps([file,files.look_of(file)],ensure_ascii=False)
        with open(os.open(os.path.join(shelf(),ident),os.O_WRONLY|os.O_CREAT|os.O_APPEND,0o600),'a',encoding='utf-8') as f:f.write(row+'\n')
    except OSError:pass # then Undo leaves that one where it is
def proof(ident):
    """Each file made for this change, and how it looked."""
    out={}
    try:
        with open(kit.data('undo-made',ident),encoding='utf-8') as f:rows=f.read().splitlines()
    except (OSError,ValueError):return out
    for row in rows:
        try:file,look=json.loads(row);out[file]=look
        except (ValueError,TypeError):pass # cut off half way
    return out
def running(pid):
    try:os.kill(int(pid),0);return True
    except (ValueError,ProcessLookupError):return False
    except OSError:return True
def forget_private(whose=None):
    """A private session leaves nothing behind. Its changes can be undone until that session ends.
    whose: one Flick's own. Otherwise all whose app is no longer running."""
    def stays(e):
        mine=e.get('private')
        if not mine:return True
        if whose is not None:return mine!=whose
        app=str(mine).partition(':')[0]
        return bool(app) and not kit.WINDOWS and running(app)
    with kit.Locked('undo'):
        found=entries();kept=[e for e in found if stays(e)]
        if len(kept)!=len(found):keep(kept)
def last(which=''):
    """The one with this id, or the newest whose title has these words."""
    if re.fullmatch(r'[0-9a-f]{32}',which):return next((e for e in entries() if e['id']==which),None)
    words=which.casefold().split()
    return next((e for e in reversed(entries()) if all(w in e['title'].casefold() for w in words)),None)
def settle(ident):
    """It has been taken back, or never happened."""
    with kit.Locked('undo'):keep([e for e in entries() if e['id']!=ident])
