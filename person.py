"""Details someone chose to save, such as their phone number, so forms can be filled without asking again.

They are encrypted on this computer with a key in its keychain. A model only ever sees that a detail exists and writes
`{me.phone}` in its place. Flick puts the real value in at the last moment, and takes it out again of what it reads back.
"""
import json, os, re, subprocess, sys, threading, time
import kit
from kit import tool, Done, Refused, WINDOWS

SECRET=re.compile(r'(?i)pass ?(?:word|code|phrase)|\bpin\b|\bcvv?\b|\bcvc\b|security code|one.?time|\botp\b|verification code|recovery|secret|\btoken\b|api.?key|private key|card (?:number|no)|(?:credit|debit) card|bank log')
COMMON=dict(name='full name',fullname='full name',first='first name',surname='last name',family='last name',mobile='phone',cell='phone',telephone='phone',phone_number='phone',mobile_number='phone',mail='email',email_address='email',
            home_address='address',street_address='address',dob='date of birth',birthday='date of birth',birth_date='date of birth',zip='postcode',post_code='postcode',zip_code='postcode')
PLACE=re.compile(r'\{me\.([\w -]{1,40})\}',re.I)
FILL='Fill in your saved details' # the question before they go into an app
OPEN=set() # apps they agreed to in this request
_lock=threading.Lock();_kept=(None,None)

def path():return kit.data('details')
def key(name):
    word=re.sub(r'[^\w ]+',' ',str(name).replace('_',' ')).strip().lower();word=re.sub(r'^(?:my|the|our) ','',' '.join(word.split()))
    return COMMON.get(word.replace(' ','_'),word)[:40]
def luhn(value):
    d=[int(c) for c in re.sub(r'\D','',value)]
    return 13<=len(d)<=19 and sum(n if i%2 else (n*2-9 if n>4 else n*2) for i,n in enumerate(d,len(d)%2))%10==0

def sealed(text):
    if os.environ.get('FLICK_PLAIN'):return text # tests only
    if WINDOWS:return protect(text.encode()).hex()
    import hands
    return hands.ask('seal',text=text)['sealed']
def opened(blob):
    if os.environ.get('FLICK_PLAIN'):return blob
    if WINDOWS:return protect(bytes.fromhex(blob),False).decode()
    import hands
    return hands.ask('open',sealed=blob)['text']
def protect(data,on=True):
    """Windows ties this to the person's own sign-in."""
    import ctypes
    from ctypes import wintypes
    class Blob(ctypes.Structure):_fields_=[('n',wintypes.DWORD),('p',ctypes.POINTER(ctypes.c_char))]
    a=Blob(len(data),ctypes.create_string_buffer(data,len(data)));b=Blob()
    call=ctypes.windll.crypt32.CryptProtectData if on else ctypes.windll.crypt32.CryptUnprotectData
    if not call(ctypes.byref(a),None,None,None,None,1,ctypes.byref(b)):raise Refused('Windows couldn’t open your saved details.')
    out=ctypes.string_at(b.p,b.n);ctypes.windll.kernel32.LocalFree(b.p);return out

def details():
    """Every saved detail. Read once, and again only after it changes."""
    global _kept
    try:stamp=os.stat(path()).st_mtime_ns
    except OSError:return {}
    with _lock:
        if _kept[0]!=stamp:
            with open(path(),encoding='utf-8') as f:_kept=(stamp,json.loads(opened(f.read())))
        return dict(_kept[1])
def keep(found):
    global _kept
    with _lock:
        _kept=(None,None)
        if found:kit.write(path(),sealed(json.dumps(found,ensure_ascii=False)))
        elif os.path.exists(path()):os.unlink(path())
def save(name,value):
    name=key(name);value=' '.join(str(value).split())
    if not name or not value:raise Refused('Give the name of the detail and its value.')
    if SECRET.search(name) or luhn(value) or re.search(r'(?i)-----BEGIN|\bpassword\b',value):raise Refused('Flick never saves passwords, PINs, codes or card numbers. Your password manager is the right place for those.')
    if len(value)>300:raise Refused('That is too long for a saved detail.')
    with kit.Locked('details'):found=details();found[name]=value;keep(found)
    return name

def real(text):
    """Put saved values where a model wrote their names."""
    if not isinstance(text,str) or '{me.' not in text.lower():return text
    found=details()
    def one(m):
        name=key(m[1])
        if name not in found:raise Refused(f'“{name}” is not saved. Ask for it, or leave that field empty.')
        return found[name]
    return PLACE.sub(one,text)
def mask(text):
    """Take saved values back out before a model reads the screen. Names stay, since they are everywhere."""
    if not text or not os.path.exists(path()):return text
    try:found=details()
    except Refused:return text
    for name,value in sorted(found.items(),key=lambda i:-len(i[1])):
        if 'name' in name or len(value)<5:continue
        text=text.replace(value,'{me.'+name+'}')
        digits=re.sub(r'\D','',value)
        if len(digits)>=7 and re.fullmatch(r'[\d\s()+./-]+',value):text=re.sub(r'(?<!\d)\+?'+r'[\s()./-]*'.join(digits)+r'(?!\d)','{me.'+name+'}',text)
    return text
def line():
    """What a model is told: which details exist, never what they are."""
    try:names=sorted(details())
    except Refused:return ''
    return 'Details they saved for forms: '+', '.join('{me.'+n+'}' for n in names)+'. Write the braces where the value belongs, in set, type or papers.fill, and Flick fills it in. Never guess any other detail.' if names else ''

@tool('me.save','save one of their own details for forms, only when they ask to. name: phone, address, date of birth...',effect=kit.CHANGE,says=lambda a:f'Saving your {key(a["name"])}')
def save_detail(job,name,value):
    if job.private:raise Refused('Private mode is on, so nothing is saved.')
    old=details().get(key(name));name=save(name,value)
    if details().get(name)!=' '.join(str(value).split()):raise Refused('That could not be saved.')
    return Done(f'{"Changed" if old else "Saved"} your {name}. It stays on this computer, encrypted. You can see and remove it in Settings, Memory.')
@tool('me.forget','remove a saved detail, or all of them with name "everything"',effect=kit.CHANGE,says='Removing it')
def forget(job,name):
    found=details();word=key(name)
    if word in ('everything','all','all of them'):keep({});return Done('Removed every saved detail.')
    if word not in found:raise Refused(f'“{word}” is not saved. Saved: {", ".join(sorted(found)) or "nothing"}.')
    del found[word];keep(found);return Done(f'Removed your {word}.')

def main(args):
    """For Settings: list, set (value on standard input), remove."""
    if args[:1]==['set']:save(args[1],sys.stdin.read())
    elif args[:1]==['remove']:found=details();found.pop(key(args[1]),None);keep(found)
    return dict(details=[dict(name=n,value=v) for n,v in sorted(details().items())])
if __name__=='__main__':
    try:out=main(sys.argv[1:])
    except Refused as no:out=dict(error=str(no))
    sys.stdout.write(json.dumps(out,ensure_ascii=False))
