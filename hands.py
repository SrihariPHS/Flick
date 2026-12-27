"""The native helper beside Flick: documents, forms, the Trash and private notes. See Hands.swift."""
import json, os, subprocess
from kit import Refused, WINDOWS

def path():
    here=os.path.dirname(os.path.realpath(__file__))
    return next((p for p in (os.environ.get('FLICK_HANDS',''),os.path.join(here,'Hands'),os.path.join(here,'dist/Flick.app/Contents/Resources/Hands')) if p and os.access(p,os.X_OK)),'')
def ask(job,timeout=90,**q):
    if WINDOWS or os.environ.get('FLICK_WINHANDS'):
        import winhands;return winhands.ask(job,**q)
    helper=path()
    if not helper:raise Refused('Part of Flick is missing. Install it again.')
    try:done=subprocess.run([helper,job],input=json.dumps(q).encode('utf-8','surrogateescape'),capture_output=True,timeout=timeout)
    except subprocess.TimeoutExpired:raise Refused('That took too long, so Flick stopped it. Try fewer or smaller files.')
    try:out=json.loads(done.stdout)
    except ValueError:raise Refused('That document couldn’t be read. It may be damaged.')
    if out.get('error'):raise Refused(out['error'])
    return out
def trash(paths):return ask('trash',paths=paths)['now']
