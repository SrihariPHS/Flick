"""Details someone chose to save, such as their phone number, so forms can be filled without asking again.

They are encrypted on this computer with a key in its keychain. A model only ever sees that a detail exists and writes
`{me.phone}` in its place. Flick puts the real value in at the last moment, and takes it out again of what it reads back.
"""
import base64, json, os, re, subprocess, sys, tempfile, threading, time
import kit
from kit import tool, Done, Refused, WINDOWS

SECRET=re.compile(r'(?i)pass ?(?:word|code|phrase)|\bpin\b|\bcvv?\b|\bcvc\b|security code|one.?time|\botp\b|verification code|recovery|secret|\btoken\b|api.?key|private key|card (?:number|no)|(?:credit|debit) card|bank log')
# The same, said along with something harmless: "4 Elm Rd, and my pin is 1234". A street may well be called Pin Oak Drive.
HELD=re.compile(r'(?i)-----BEGIN|\b(?:pass ?(?:word|code|phrase)|security code|verification code|recovery (?:code|key)|api.?key|private key)s?\b|\b(?:pin|cvv?|cvc|otp|token|secret)\b(?:\W+(?:is|are|was|number|no|code|for|the|my|bank|card|phone))*\W+\S*\d')
COMMON=dict(name='full name',fullname='full name',first='first name',surname='last name',family='last name',mobile='phone',cell='phone',telephone='phone',phone_number='phone',mobile_number='phone',mail='email',email_address='email',
            home_address='address',street_address='address',dob='date of birth',birthday='date of birth',birth_date='date of birth',zip='postcode',post_code='postcode',zip_code='postcode')
PLACE=re.compile(r'\{me\.([\w -]{1,40})\}',re.I)
FILL='Fill in your saved details' # the question before they go into an app
OPEN=set() # which details they agreed to in this request, each with the app it may go into: (app, name)
GIVEN=set() # what they typed into the card for a request: (which request, name)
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
    if SECRET.search(name) or luhn(value) or HELD.search(value):raise Refused('Flick never saves passwords, PINs, codes or card numbers. Your password manager is the right place for those.')
    if len(value)>300:raise Refused('That is too long for a saved detail.')
    with kit.Locked('details'):found=details();found[name]=value;keep(found)
    return name

def parts(found):
    """What follows from the saved ones, for forms with a box for each part. A saved one of the same name wins."""
    out={}
    whole=found.get('full name','').split()
    if len(whole)>1:out.update({'first name':whole[0],'last name':whole[-1]})
    home=re.fullmatch(r'(.+?)[,\n]\s*(.+?)[\s,]+([A-Z]{2,3})[\s,]+(\d{4,5}(?:-\d{4})?)',found.get('address','').strip())
    if home:out.update(street=home[1],suburb=home[2],state=home[3],postcode=home[4])
    day=re.fullmatch(r'(\d{1,2})[-/. ](\d{1,2})[-/. ](\d{4})',found.get('date of birth',''))
    if day and int(day[2])<=12:out.update({'day of birth':day[1],'month of birth':day[2],'year of birth':day[3]})
    return {k:v for k,v in out.items() if k not in found}
def real(text):
    """Put saved values where a model wrote their names."""
    if not isinstance(text,str) or '{me.' not in text.lower():return text
    found=details();found.update(parts(found))
    def one(m):
        name=key(m[1])
        if name not in found:raise Refused(f'“{name}” is not saved. Ask for it, or leave that field empty.')
        return found[name]
    return PLACE.sub(one,text)
MONTHS='January February March April May June July August September October November December'.split()
STREET=dict(street='st',road='rd',avenue='ave',drive='dr',court='ct',place='pl',lane='ln',crescent='cres',parade='pde',highway='hwy',boulevard='blvd',terrace='tce',circuit='cct',close='cl')
GAP=r'[\s,]+'
def born(value):
    """A date as the ways a page may write it. Which of two small numbers is the month is anyone's guess, so both."""
    m=re.fullmatch(r'(\d{4})[-/. ](\d{1,2})[-/. ](\d{1,2})',value)
    if m:y,pairs=m[1],[(int(m[3]),int(m[2]))]
    elif m:=re.fullmatch(r'(\d{1,2})[-/. ](\d{1,2})[-/. ](\d{4})',value):y,pairs=m[3],[(int(m[1]),int(m[2])),(int(m[2]),int(m[1]))]
    else:
        m=re.search(r'\b(\d{1,2})(?:st|nd|rd|th)?\b.*?\b(\d{4})\b',value);month=next((n for n,w in enumerate(MONTHS,1) if re.search(r'(?i)\b'+w[:3],value)),0)
        if not m or not month:return []
        y,pairs=m[2],[(int(m[1]),month)]
    out=[]
    for d,n in {p for p in pairs if 1<=p[1]<=12 and 1<=p[0]<=31}:
        name=MONTHS[n-1];word=f'(?:{name}|{name[:3]})\\.?';day=f'0?{d}(?:st|nd|rd|th)?';short=f'(?:{y}|{y[2:]})'
        out+=[rf'(?<!\d){y}[-/. ]0?{n}[-/. ]0?{d}(?!\d)',rf'(?<!\d)0?{d}[-/. ]0?{n}[-/. ]{short}(?!\d)',rf'(?<!\d)0?{n}[-/. ]0?{d}[-/. ]{short}(?!\d)',rf'(?<!\d){day}[\s-]+(?:of )?{word}[\s,-]+{short}(?!\d)',rf'\b{word}\s+{day}[\s,]+{short}(?!\d)']
    return out
def shapes(name,value):
    """How a saved value can look on a page, as patterns. A name is left alone: it is on half of what anyone sees."""
    if re.search(r'\bname\b',name) or len(value)<5:return []
    if 'birth' in name and born(value):return born(value)
    digits=re.sub(r'\D','',value);sep=r'[\s()./-]*'
    if len(digits)>=7 and re.fullmatch(r'[\d\s()+./-]+',value):
        # With or without the country in front, and the 0 that goes when it is there.
        cores=[digits[n:] for n in (1,2,3)] if value.startswith('+') else [digits.lstrip('0')] if digits[0]=='0' else []
        return [r'(?<!\d)(?:\+?\d{1,3}'+sep+r')?\(?0?'+sep+sep.join(c)+r'(?!\d)' for c in cores if len(c)>=8]+[r'(?<!\d)\(?\+?'+sep.join(digits)+r'(?!\d)']
    words=[w for w in re.split(GAP,value) if w];flat=lambda ws:GAP.join(f'(?:{re.escape(w)}|{STREET[w.casefold()]}\\.?)' if w.casefold() in STREET else re.escape(w) for w in ws)
    out=[r'(?<!\w)'+flat(words)+r'(?!\w)']
    if 'address' in name and '@' not in value:
        # A form often has the street in a box of its own.
        street=re.split(r'[,\n]',value)[0].split()
        if len(street)>1 and street!=words:out.append(r'(?<!\w)'+flat(street)+r'(?!\w)')
    return out
def fields(found):
    """A name or a postcode is too common to hide wherever it stands, but as the whole of a field it is theirs."""
    every={**found,**parts(found)}
    return [(n,r'(?<== ")'+GAP.join(map(re.escape,v.split()))+r'(?=")') for n,v in sorted(every.items(),key=lambda i:-len(i[1])) if len(v)>1 and not shapes(n,v) and (re.search(r'\bname\b',n) or len(v)>3) and 'birth' not in n]
_shapes=(None,[])
def patterns():
    """Every saved value that is kept from models, longest first. Raises Refused when they can't be read."""
    global _shapes
    found=details();stamp=tuple(sorted(found.items()))
    if _shapes[0]!=stamp:_shapes=(stamp,[(n,p,re.compile(p,re.I)) for n,p in [(n,p) for n,v in sorted(found.items(),key=lambda i:-len(i[1])) for p in shapes(n,v)]+fields(found)])
    return _shapes[1]
def mask(text):
    """Take saved values back out before a model reads something. A name stays, except as the whole of a field."""
    if not text or not os.path.exists(path()):return text
    try:kept=patterns()
    except Refused:return text # nothing can have been filled in either: the values can't be opened
    for name,_,shape in kept:text=shape.sub('{me.'+name+'}',text)
    return text

LEFT_OUT='[A picture was left out here, because Flick could not make sure that none of their saved details are in it. Work from the text.]'
def veil(data):
    """A picture with saved details painted over, the same one when it has none, or None when that can't be told."""
    if not os.path.exists(path()):return data
    try:
        kept=[p for _,p,_ in patterns()]
        if not kept:return data
        import hands
        with tempfile.TemporaryDirectory(prefix='flick-veil-') as folder:
            a,b=os.path.join(folder,'a'),os.path.join(folder,'b.png')
            with open(a,'wb') as f:f.write(data)
            if not hands.ask('veil',timeout=8,path=a,to=b,patterns=kept)['hidden']:return data
            with open(b,'rb') as f:return f.read()
    except (Refused,OSError,KeyError):return None
def clean(item):
    """Everything on its way to a model, whatever its shape: words masked, pictures veiled."""
    if isinstance(item,str):return mask(item)
    if isinstance(item,list):return [clean(i) for i in item]
    if not isinstance(item,dict):return item
    kind=item.get('type')
    if kind=='localImage' and item.get('path'):
        try:
            with open(item['path'],'rb') as f:was=f.read()
        except OSError:return item
        now=veil(was)
        if now is was:return item
        if now is None:return dict(type='text',text=LEFT_OUT,text_elements=[])
        return dict(type='image',url='data:image/png;base64,'+base64.b64encode(now).decode())
    if kind=='inputImage' and str(item.get('imageUrl','')).startswith('data:'):
        head,_,data=item['imageUrl'].partition(',');was=base64.b64decode(data);now=veil(was)
        return item if now is was else dict(type='inputText',text=LEFT_OUT) if now is None else dict(item,imageUrl='data:image/png;base64,'+base64.b64encode(now).decode())
    if kind=='image' and (item.get('data') or isinstance(item.get('source'),dict) and item['source'].get('data')):
        inner=item.get('source') or item;was=base64.b64decode(inner['data']);now=veil(was)
        if now is was:return item
        if now is None:return dict(type='text',text=LEFT_OUT)
        data=base64.b64encode(now).decode()
        return dict(item,source=dict(item['source'],data=data,media_type='image/png')) if item.get('source') else dict(item,data=data,mimeType='image/png')
    return {k:clean(v) for k,v in item.items()}
def outgoing(text):
    """A whole message: lines of JSON, or plain words."""
    if not os.path.exists(path()):return text
    def one(line):
        if line[:1]!='{':return mask(line)
        try:return json.dumps(clean(json.loads(line)))
        except ValueError:return mask(line)
    return '\n'.join(map(one,text.split('\n'))) if text[:1]=='{' else mask(text)
class Gate:
    """The pipe to a model. Nothing is written to it without going through here."""
    def __init__(self,pipe):self.pipe=pipe
    def write(self,text):return self.pipe.write(outgoing(text))
    def __getattr__(self,name):return getattr(self.pipe,name)

ASKED=re.compile(r"(?i)\b(?:fill|put|enter|type|add|use|complete|write)\b.{0,60}?\bmy\b(.*)",re.S)
ALL=re.compile(r'(?i)\b(?:details|info|information)\b')
# The longer name first, and each word counts once: “my email address” is no street, and “my first name” no surname.
KINDS=((r'e-?mails?(?: address(?:es)?)?',('email',)),(r'(?:first|given) name',('first name',)),(r'(?:last|family) name|surname',('last name',)),(r'(?:full )?names?',('full name','first name','last name')),
       (r'date of birth|birthday|dob|birth ?date',('date of birth','day of birth','month of birth','year of birth')),(r'post ?code|zip(?: code)?',('postcode',)),
       (r'(?:phone|telephone|mobile|cell)(?: (?:phone|number))*',('phone',)),(r'(?:(?:home|street|postal|mailing) )?address',('address','street','suburb','state','postcode')))
USUAL={n for _,names in KINDS for n in names}
def allowed(words):
    """The details they asked for in so many words. “My details” is all that forms usually want, and not a passport."""
    m=ASKED.search(words or '')
    if not m or re.search(r"(?i)\b(?:don['’]?t|do not|without|never|not)\b",words):return set()
    left=m[1];out=set(USUAL) if ALL.search(left) else set()
    try:own=sorted((n for n in details() if n not in USUAL),key=len,reverse=True)
    except Refused:own=[]
    for way,names in (*((re.escape(n),(n,)) for n in own),*KINDS):
        rest=re.sub(rf'(?i)\b(?:{way})\b','|',left)
        if rest!=left:out.update(names);left=rest
    # “My number” is the phone's. “My passport number” is not.
    if re.search(r'(?i)(?:^|\band|,)\s*number\b',left):out.add('phone')
    return out
def grant(app,names):OPEN.update((app.casefold(),n) for n in names)
def agreed(words,app):
    """“Fill this in with my details” is the yes, for the app in front of them when they said it and no other."""
    if app:grant(app,allowed(words))
def named(text):
    """The saved details some steps or answers would put in."""
    return list(dict.fromkeys(key(n) for n in PLACE.findall(text)))
def spoken(text):
    """For people: a placeholder a model repeated, in words."""
    return PLACE.sub(lambda m:'your '+key(m[1]),text) if isinstance(text,str) and '{me.' in text.lower() else text
KNOWN='phone|mobile|cell|telephone|email|address|home address|street address|postal address|date of birth|birthday|dob|medicare|licen[cs]e|passport|postcode|zip'
TOLD=re.compile(rf"(?is)^\W*(?:(?:hey|ok|okay|flick|please|can you|could you|will you)\W+)*(?:save|remember|store|keep|note(?: down)?|update|change)\b(?: that)? my (?:saved )?({KNOWN})(?: (?:number|no|address|code))?\b.{{0,24}}?(?:\bis\b|\bto\b|\bas\b|\bits\b|\bit[’']s\b|:|,)\s*(.+?)\s*$")
# “Change my email on this account to …” is work to do there, not a detail to keep.
ELSEWHERE=re.compile(r"(?i)\b(?:on|in|for|to|with|at|under) (?:this|that|the|my|their|our)\b(?! (?:next time|future|later|forms?\b(?! in front)))")
def told(words):
    """“Save my phone number, it's 0412…” as (name, value), so it can be kept without any model hearing it."""
    m=TOLD.match(words or '')
    if not m or ELSEWHERE.search(words):return None
    value=re.sub(r"(?i)[\s,.]*\b(?:for (?:me|forms|later|next time)|please|thanks|thank you)\W*$",'',re.sub(r"(?i)^(?:(?:it|that)[’']?s|is|to|as)\s+",'',m[2])).strip(' .,“”"')
    name=key(m[1])
    fits=dict(phone=r'\+?[\d\s()./-]{7,20}',email=r'\S+@\S+\.\S+',postcode=r'[\w ]{3,9}').get(name)
    if fits and not re.fullmatch(fits,value) or not re.search(r'\d|@',value):return None
    return name,value
def line():
    """What a model is told: which details exist, never what they are."""
    try:found=details();names=sorted({*found,*parts(found)})
    except Refused:return ''
    return 'Details they saved for forms: '+', '.join('{me.'+n+'}' for n in names)+'. Write the braces where the value belongs, in set, type or papers.fill, and Flick fills it in. Never guess any other detail.' if names else ''

@tool('me.ask','ask them for details of theirs that a form needs and that are not saved. They type them into a private card, so you never see them. names: phone, address, date of birth... Only what the form in front really needs, all at once',effect=kit.CHANGE,says='Waiting for you to fill in the card')
def ask_details(job,names):
    if job.private:raise Refused('Private mode is on, so nothing is saved. Leave those fields for them.')
    if isinstance(names,str):names=[names]
    # Some write them all as one text. What takes more than a few words is a question, not a detail.
    names=[n.strip() for one in names for n in re.split(r',|\band\b',str(one)) if n.strip() and len(n.split())<5]
    if not names:raise Refused('Name the details, such as phone or address.')
    have=lambda:(lambda f:{**f,**parts(f)})(details())
    want=list(dict.fromkeys(key(n) for n in names))[:6];bad=[n for n in want if SECRET.search(n)]
    if bad:raise Refused(f'Flick never asks for {bad[0]}. Leave that field for them to fill in.')
    want=[n for n in want if n and n not in have()]
    if want:job.app('details',names=want,wait=300,stopped=job.stopped)
    got=[n for n in want if n in have()];GIVEN.update((job.request,n) for n in got);left=[n for n in want if n not in got]
    if not got and want:raise Refused('They chose not to give '+', '.join(left)+'. Leave those fields empty and say so.')
    return 'Saved, and yours to place: '+', '.join('{me.'+n+'}' for n in (got or [key(n) for n in names]))+'. Write the braces where the value belongs.'+(' They left out '+', '.join(left)+'.' if left else '')
@tool('me.save','save a detail for forms that they wrote in this request, only when they ask to. name: phone, address, date of birth...',effect=kit.CHANGE,says=lambda a:f'Saving your {key(a["name"])}')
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
