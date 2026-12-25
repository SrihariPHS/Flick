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
def add(title,tool,args,private=False):
    entry=dict(id=uuid.uuid4().hex,title=title,tool=tool,args=args,at=time.time(),**(dict(private=True) if private else {}))
    with kit.Locked('undo'):kit.write(path(),json.dumps((entries()+[entry])[-KEEP:],ensure_ascii=False))
    return entry['id']
def over(ident):
    """The change has been made, or has stopped. New files are taken away again only while they still look as they do now."""
    import files
    with kit.Locked('undo'):
        found=entries();mine=next((e for e in found if e['id']==ident and e['tool']=='files.uncopy'),None)
        if mine:mine['args']['looks']={p:files.look_of(p) for p in mine['args']['copies'] if os.path.lexists(p)};kit.write(path(),json.dumps(found,ensure_ascii=False))
def forget_private():
    """A private session leaves nothing behind. Its changes can be undone until it ends, or until Flick starts again."""
    with kit.Locked('undo'):
        found=entries();kept=[e for e in found if not e.get('private')]
        if len(kept)!=len(found):kit.write(path(),json.dumps(kept,ensure_ascii=False))
def last(which=''):
    """The one with this id, or the newest whose title has these words."""
    if re.fullmatch(r'[0-9a-f]{32}',which):return next((e for e in entries() if e['id']==which),None)
    words=which.casefold().split()
    return next((e for e in reversed(entries()) if all(w in e['title'].casefold() for w in words)),None)
def settle(ident):
    """It has been taken back, or never happened."""
    with kit.Locked('undo'):kit.write(path(),json.dumps([e for e in entries() if e['id']!=ident],ensure_ascii=False))
