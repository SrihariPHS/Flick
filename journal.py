"""What Flick changed, and how to take it back.

An entry is written before the change starts. If Flick stops half way, the entry is still there, and the tool that
undoes it looks at what really happened instead of trusting the plan.
"""
import json, os, time, uuid
import kit

KEEP=50
def path():return kit.data('undo.json')
def entries():
    try:
        with open(path(),encoding='utf-8') as f:found=json.load(f)
        return [e for e in found if isinstance(e,dict) and {'id','title','tool','args'}<=set(e)]
    except (OSError,ValueError,TypeError):return []
def add(title,tool,args):
    entry=dict(id=uuid.uuid4().hex,title=title,tool=tool,args=args,at=time.time())
    with kit.Locked('undo'):kit.write(path(),json.dumps((entries()+[entry])[-KEEP:],ensure_ascii=False))
    return entry['id']
def last(which=''):
    words=which.casefold().split()
    return next((e for e in reversed(entries()) if all(w in e['title'].casefold() for w in words)),None)
def settle(ident):
    """It has been taken back, or never happened."""
    with kit.Locked('undo'):kit.write(path(),json.dumps([e for e in entries() if e['id']!=ident],ensure_ascii=False))
