"""The door the app itself uses for things that need no model: undo, saved details and what they taught it. One JSON answer each."""
import json, sys
import kit

def main(args):
    kit.load();what,args=(args[0] if args else ''),args[1:]
    if what=='undo':
        reply=kit.call('undo',dict(which=' '.join(args)),kit.Job())
        return dict(ok=reply.ok,said=reply.done or reply.text)
    if what=='private-over':
        import journal;journal.forget_private(':'.join(args[:2]) if args else None);return dict(ok=True)
    if what=='details':
        import person;return person.main(args)
    if what=='taught':
        import taught;return taught.main(args)
    raise kit.Refused('Unknown request.')
if __name__=='__main__':
    try:out=main(sys.argv[1:])
    except kit.Refused as no:out=dict(error=str(no))
    except Exception as problem:out=dict(error=f'{type(problem).__name__}: {problem}')
    sys.stdout.write(json.dumps(out,ensure_ascii=False))
