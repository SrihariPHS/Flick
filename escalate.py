"""Asking someone you trust for help.

While Flick looks into a problem it keeps a short private record: what was wrong in the person's own words, what was
found, what was tried and whether it held. When that isn't enough, the record becomes a page someone else can act on.
The person sees every word before it goes anywhere, and sends it themselves. Flick never opens this computer to
anyone: a shared screen is Tandem's job, started by the person, on screen the whole time, and ended by them.
"""
import json, os, platform, re, subprocess, sys, time, urllib.parse
import kit
from kit import tool, Ask, Done, Refused, CHANGE

SAME=6*3600 # a problem picked up again within this many seconds is the same one
def path():return kit.data('help.json')
def case():
    try:
        with open(path(),encoding='utf-8') as f:c=json.load(f)
        if isinstance(c,dict) and time.time()-c.get('at',0)<SAME:return c
        os.unlink(path());return None # nobody is on it any more, so it doesn't stay on the disk
    except (OSError,ValueError):return None
def keep(c):
    c['at']=time.time()
    try:kit.write(path(),json.dumps(c,ensure_ascii=False))
    except OSError:pass
def checked(words,result):
    c=case();words=clean(words or '')
    if not c or not set(result['areas'])&set(c['areas']):c=dict(began=time.time(),words=[],areas=[],found=[],fine=[],tried=[])
    c['areas']=sorted(set(c['areas'])|set(result['areas']))
    if words and words not in c['words']:c['words']=(c['words']+[words[:300]])[-3:]
    # The latest look replaces the earlier one, so a repaired fault isn't reported as still there.
    old=[f for f in c['found'] if f['area'] not in result['areas']]
    c['found']=old+[dict(area=f['area'],title=f['title'],because=f['because'],sure=f['sure']) for f in result['found'] if f['sure']!='note'][:8]
    c['fine']=(c['fine']+[t for t in result['fine'] if t not in c['fine']])[-12:]
    keep(c)
def tried(what,worked):
    c=case() or dict(began=time.time(),words=[],areas=[],found=[],fine=[],tried=[])
    c['tried']=(c['tried']+[dict(what=what,worked=worked)])[-12:];keep(c)

# What a helper doesn't need: who and where this is, and anything that opens something.
HIDE=[(re.compile(r'(?i)\b(?:[0-9a-f]{2}[:-]){5}[0-9a-f]{2}\b'),'[hidden]'),(re.compile(r'\b(?:\d{1,3}\.){3}\d{1,3}\b'),'[address hidden]'),(re.compile(r'[\w.+-]+@[\w-]+\.[\w.]+'),'[email hidden]'),
      (re.compile(r'(?i)\b(pass(?:word|code)?|pin|code|key|token)(\s*(?:is|was|:|=)\s*)\S+'),r'\1\2[hidden]'),(re.compile(r"(?i)\b(pass(?:word|code|phrase)?|pin)((?:['’]s)?\s+)(?=\S*\d)\S+"),r'\1\2[hidden]'),(re.compile(r'\b(?:\d[ -]?){12,19}\b'),'[number hidden]')]
def clean(text):
    text=str(text)
    for pattern,put in HIDE:text=pattern.sub(put,text)
    return text.replace(kit.home(),'~')
def machine():
    if sys.platform=='win32':return 'Windows '+platform.release()+' ('+platform.version()+')'
    try:model=subprocess.run(['sysctl','-n','hw.model'],capture_output=True,text=True,timeout=3).stdout.strip()
    except (OSError,subprocess.SubprocessError):model=''
    return 'macOS '+platform.mac_ver()[0]+(f' on {model}' if model else '')
def summary(note=''):
    """Plain enough for the person to check, exact enough for the helper to skip what was already done."""
    c=case()
    if not c and not note:return []
    c=c or dict(words=[],found=[],fine=[],tried=[])
    out=[]
    if c['words']:out.append('The problem: “'+'” and “'.join(c['words'])+'”')
    if note:out.append('Also: '+note)
    out.append('Computer: '+machine())
    if c['found']:out.append('What Flick found:');out+=['• '+f['title']+'. '+f['because'] for f in c['found']]
    good=[t for t in c['tried'] if t['worked']];bad=[t for t in c['tried'] if not t['worked']]
    if good:out.append('Changed and confirmed:');out+=['• '+t['what'] for t in good]
    if bad:out.append('Tried, and it did not work:');out+=['• '+t['what'] for t in bad]
    if not c['tried']:out.append('Nothing has been changed yet.')
    if c['fine']:out.append('Already ruled out: '+'; '.join(c['fine'])+'.')
    return [clean(line) for line in out]

WAYS=dict(copy='Copy this to send',mail='Put this in a new email',messages='Put this in a new message')
def run(*args,put=None):
    try:return subprocess.run(args,input=put,text=True,capture_output=True,timeout=8).returncode==0
    except (OSError,subprocess.SubprocessError):return False
def deliver(way,text):
    if way=='copy':return run('clip.exe',put=text) if sys.platform=='win32' else run('pbcopy',put=text)
    body=urllib.parse.quote(text)
    link='mailto:?subject='+urllib.parse.quote('Can you help me with my computer?')+'&body='+body if way=='mail' else 'sms:&body='+body
    if sys.platform=='win32':
        try:os.startfile(link);return True
        except OSError:return False
    return run('open',link)

@tool('help.summary','write up a problem for someone they trust: what was found and tried. They review it, then send it. way: copy|mail|messages. note: anything they want added',effect=CHANGE,says='Writing down what was found and tried')
def ask_someone(job,person='',way='copy',note=''):
    if way not in WAYS:raise Refused('way is copy, mail or messages.')
    lines=summary(note)
    if not lines:raise Refused('Nothing has been looked into yet. Use mend.check first, or pass a note in their words.')
    text='\n'.join(lines);who=person.strip()[:40]
    def go(job):
        if not deliver(way,text):raise Refused('That did not open.' if way!='copy' else 'It could not be copied.')
        return Done({'copy':'Copied. Paste it to '+(who or 'the person you trust')+'.','mail':'It’s in a new email. Choose who it goes to, then send it yourself.','messages':'It’s in a new message. Choose who it goes to, then send it yourself.'}[way])
    return Ask(WAYS[way]+(' to '+who if who else '')+'?',go,lines)

def tandem():
    """Tandem as installed here, or None. Flick knows how to open it and nothing else about it."""
    if sys.platform=='win32':
        spot=os.path.join(os.environ.get('LOCALAPPDATA',''),'Programs','Tandem','Tandem.exe');return spot if os.path.exists(spot) else None
    return next((p for p in ('/Applications/Tandem.app',os.path.join(kit.home(),'Applications/Tandem.app')) if os.path.isdir(p)),None)
@tool('help.tandem','open Tandem so someone they trust can see this screen. Only when they ask for that',effect=CHANGE,says='Looking for Tandem')
def screen(job):
    app=tandem()
    if not app:raise Refused('Tandem is not on this computer. Offer help.summary, or the screen sharing they already use with that person, such as FaceTime.')
    def go(job):
        if sys.platform=='win32':os.startfile(app)
        elif not run('open',app):raise Refused('Tandem did not open.')
        return Done('Tandem is open. You choose who can see your screen there, and you can end it at any time.')
    return Ask('Open Tandem to share your screen?',go,['Flick only opens Tandem. Nobody is connected by this.','You choose who can see your screen, in Tandem.','You can stop sharing there at any time. Only do this with someone you know. A real company never calls you to ask for it.'])
