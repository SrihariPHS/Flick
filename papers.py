"""Letters, forms and PDFs: read them, fill them, put them together.

A form is always filled into a new copy. Signatures and declarations are left for the person, and what stayed empty is
listed. Nothing here sends or submits anything.
"""
import os, re, unicodedata
import files, hands, kit, person
from files import nice, plural
from kit import tool, Ask, Done, Refused

READS='pdf doc docx rtf rtfd odt txt md csv html htm'.split()
# Ticking one of these is a promise. Only the person can make it.
PROMISE=re.compile(r"(?i)\b(?:i|we) (?:\w+ ){0,3}?(?:declare|agree|consent|certify|confirm|accept|authori[sz]e|acknowledge|understand|have read)\b|\b(?:declaration|terms (?:and|&) conditions|signature|signed|sign here|initials?)\b")

def readable(path):return files.ext(path) in READS or files.kind_of(path)=='Pictures'
def one(path):
    path=files.exact(path)
    if not files.here(os.lstat(path)):raise Refused(f'{nice(path)} is only in the cloud. Open it once so it downloads.')
    return path
PLAINLY='txt md csv'.split()
def read(paths,pages=40,scan=True):
    """What each file says. Plain text needs no helper."""
    paths=[person.real(p) for p in paths];rest=[p for p in paths if files.ext(p) not in PLAINLY]
    found=dict(zip(rest,hands.ask('read',paths=rest,pages=pages,scan=scan)['files'])) if rest and (hands.path() or hands.WINDOWS or len(rest)==len(paths)) else {}
    return [found.get(p) or plain_text(p) for p in paths]
def plain_text(path):
    if files.ext(path) not in PLAINLY:return dict(error='Flick can’t read this kind of file here.')
    with open(path,'rb') as f:raw=f.read(2_000_000)
    for code in ('utf-8-sig','utf-16' if raw[:2] in (b'\xff\xfe',b'\xfe\xff') else 'utf-8','cp1252','latin-1'):
        try:return dict(text=raw.decode(code),pages=1)
        except UnicodeDecodeError:pass
def flat(text):return ' '.join(re.sub(r'[^\w]+',' ',unicodedata.normalize('NFKC',text)).casefold().split())

def field_line(f):
    more=[]
    if f.get('options'):more.append('one of: '+' / '.join(map(str,f['options'][:20])))
    if f.get('limit'):more.append(f'up to {f["limit"]} characters')
    if f.get('locked'):more.append('locked')
    if f['kind']=='signature' or PROMISE.search(f'{f["label"]} {f["name"]}'):more.append('only they can do this one')
    now=f['value'] if f['value'] not in ('','no') else ''
    return f'{f["name"]} ({f["kind"]}) next to “{f["label"]}”'+(f' = {now}' if now else ' = empty')+(f' [{"; ".join(more)}]' if more else '')

@tool('papers.read','read letters, PDFs, forms, Word files, scans and photos of paper, and list the fields of a form',says=lambda a:'Reading '+(os.path.basename(str((a.get('paths') or [''])[0] if isinstance(a.get('paths'),list) else a.get('paths',''))) or 'it'))
def read_papers(job,paths=(),pages=40):
    wanted=[one(p) for p in paths][:20]
    if not wanted:raise Refused('Which file? Use files.find for its path.')
    out=[]
    for path,got in zip(wanted,read(wanted,pages)):
        if got.get('error'):out.append(f'{path}: {got["error"]}');continue
        text=re.sub(r'[ \t]{3,}','   ',re.sub(r'\n{3,}','\n\n',got.get('text','').strip()))
        head=f'{path} ({plural(got.get("pages",1),"page")}'+(', read from a picture, so check names and numbers' if got.get('scanned') else '')+')'
        form=got.get('fields') or []
        out.append('\n'.join(filter(None,[head,'It is a form. Fields:\n'+'\n'.join(map(field_line,form)) if form else '',person.mask(kit.clip(text,kit.LIMIT//len(wanted))) or 'No words could be read in it.'])))
    if len(wanted)>1:job.tell(f'Read {plural(len(wanted),"file")}')
    return '\n\n'.join(out)

def beside(path,to,ending):
    """Where a new copy goes: where they said, or next to the original."""
    if to:
        target=files.place(to) if os.path.isabs(to) or to[:1]=='~' or os.sep in to else os.path.join(os.path.dirname(path),to)
        if os.path.isdir(target):target=os.path.join(target,os.path.splitext(os.path.basename(path))[0]+ending)
        if not target.lower().endswith('.pdf'):target+='.pdf'
        os.makedirs(os.path.dirname(target),exist_ok=True)
    else:target=os.path.splitext(path)[0]+ending
    return files.free_name(target)

def field_value(field,value):
    """Resolve only unambiguous choices. A guess here changes the person's answer."""
    name=field['label'] or field['name']
    if field['kind']=='tick':
        answer=value.strip().casefold()
        if answer in ('yes','true','1','on','x','ticked','checked'):return 'yes'
        if answer in ('no','false','0','off','unticked','unchecked'):return 'no'
        raise Refused(f'Is “{name}” a yes or a no?')
    if field['kind'] in ('choice','list') and field.get('options'):
        options=field['options']
        exact=[o for o in options if str(o).strip().casefold()==value.strip().casefold()]
        matches=exact or [o for o in options if flat(value) and flat(str(o))==flat(value)]
        if len(matches)!=1:raise Refused(f'“{name}” takes one of: '+', '.join(map(str,options))+'.')
        return matches[0]
    return value

@tool('papers.fill','fill in a PDF form as a new copy. values: {"field name or printed label": "answer"}. Never invent an answer: leave unknown ones out',effect=kit.CHANGE,says='Filling in the form')
def fill(job,path,values,to=''):
    path=one(path)
    if not isinstance(values,dict):
        import json
        try:values=json.loads(values)
        except (ValueError,TypeError):values=None
    if not isinstance(values,dict) or not values:raise Refused('values should be a JSON object of fields and answers.')
    asked=[n for n in person.named(' '.join(map(str,values.values()))) if n not in person.allowed(job.words) and (job.request,n) not in person.GIVEN]
    if asked and not job.agreed:
        def go(job):job.agreed=True;return fill(job,path,values,to)
        return Ask(f'Put your {", ".join(asked[:-1])+" and "+asked[-1] if len(asked)>1 else asked[0]} into “{os.path.basename(path)}”?',go,['In a new copy on this computer. Nothing is sent'])
    if files.ext(path)!='pdf':raise Refused('That is not a PDF. For a Word file, type into it in its app. A picture can be made into a PDF with papers.pdf first.')
    form=read([path],scan=False)[0]
    if form.get('error'):raise Refused(form['error'])
    fields=form.get('fields') or [];answers={k:person.real(str(v)) for k,v in values.items() if v not in (None,'')};theirs=[]
    # Filling in what was left goes on from that copy, under its next number.
    more=re.search(r' \(filled(?: (\d+))?\)$',os.path.splitext(path)[0])
    target=beside(path[:more.start()]+'.pdf' if more else path,to,f' (filled {int(more[1] or 1)+1}).pdf' if more else ' (filled).pdf')
    if fields:
        chosen={};unknown=[]
        for k,v in answers.items():
            f=match(k,fields)
            if not f:unknown.append(k);continue
            if f['kind']=='signature' or PROMISE.search(f'{f["label"]} {f["name"]}'):theirs.append(f['label'] or f['name']);continue
            if f.get('locked'):continue
            v=field_value(f,v)
            if f['name'] in chosen and chosen[f['name']]!=v:
                raise Refused(f'There are two different answers for “{f["label"] or f["name"]}”. Which should I use?')
            if f.get('limit') and len(v)>f['limit']:raise Refused(f'“{f["label"] or f["name"]}” takes up to {f["limit"]} characters.')
            chosen[f['name']]=v
        if unknown:raise Refused('The form has no field for '+', '.join(unknown[:6])+'. Its fields: '+', '.join(f['name'] for f in fields)[:1500])
        if not chosen:raise Refused('Those are for them to fill in: '+', '.join(theirs)+'.')
        job.undo(f'Filled in “{os.path.basename(target)}”','files.uncopy',dict(copies=[target],made=[]))
        after={f['name']:f for f in hands.ask('fill',path=path,to=target,values=chosen)['fields']}
        if os.path.lexists(target):job.made(target)
        wrong=[n for n,v in chosen.items() if str(after.get(n,{}).get('value','')).replace('\r\n','\n').replace('\r','\n')!=str(v).replace('\r\n','\n').replace('\r','\n')]
        if wrong:raise Refused('These did not take: '+', '.join(wrong)+f'. The copy is {nice(target)}. Open it to finish by hand.')
        empty=[f for f in after.values() if f['value']=='' and not f.get('locked')]
        sign=[f['label'] or f['name'] for f in after.values() if f['kind']=='signature' or PROMISE.search(f'{f["label"]} {f["name"]}')]
        left=[f['label'] or f['name'] for f in empty if (f['label'] or f['name']) not in sign]
        done=len(chosen)
    else:
        # A printed form with no fields. Write beside each label, only where the page is blank.
        spots=hands.ask('spots',path=path,labels=list(answers))['spots'];marks=[];nowhere=[]
        for label,v in answers.items():
            if PROMISE.search(label):theirs.append(label);continue
            here=spots.get(label) or []
            if len(here)!=1:nowhere.append(label+(' (it appears more than once)' if here else ''));continue
            spot=here[0];size=min(spot['size'],max(6,spot['room']/max(1,len(v)*0.5)));marks.append(dict(spot,size=size,text=v))
        if not marks:raise Refused('There is no blank next to '+', '.join(nowhere or theirs)+'. Use the exact words printed before the blank.')
        job.undo(f'Filled in “{os.path.basename(target)}”','files.uncopy',dict(copies=[target],made=[]))
        hands.ask('fill',path=path,to=target,values={},marks=marks)
        if os.path.lexists(target):job.made(target)
        done=len(marks);left=nowhere;sign=theirs
        if not os.path.exists(target):raise Refused('The filled copy couldn’t be saved.')
    said=f'Filled in {plural(done,"answer")} in a new copy, “{os.path.basename(target)}”.'
    if left:said+=' Still empty: '+', '.join(dict.fromkeys(left[:8]))+('…' if len(left)>8 else '')+'.'
    if sign:said+=' Left for you: '+', '.join(dict.fromkeys(sign[:4]))+'.'
    return Done(said+' Nothing was sent.',target)
def match(name,fields):
    want=flat(name)
    for test in (lambda f:f['name']==name,lambda f:flat(f['name'])==want,lambda f:flat(f['label'])==want):
        hits=[f for f in fields if test(f)]
        if len(hits)==1:return hits[0]
    hits=[f for f in fields if want and (want in flat(f['label']) or want in flat(f['name']))]
    return hits[0] if len(hits)==1 else None

@tool('papers.join','put PDFs, photos, scans and documents together into one PDF, in the order given. pages: keep only these page numbers of the result',effect=kit.CHANGE,says='Putting them together')
def join(job,paths=(),to='',pages=()):
    wanted=[one(p) for p in paths]
    if not wanted:raise Refused('Which files?')
    try:keep=[int(p) for p in pages]
    except (TypeError,ValueError):raise Refused('pages should be a list of numbers.')
    target=beside(wanted[0],to,' (pages).pdf' if keep else ' (combined).pdf' if len(wanted)>1 else '.pdf')
    job.undo(f'Made “{os.path.basename(target)}”','files.uncopy',dict(copies=[target],made=[]))
    got=hands.ask('join',paths=wanted,to=target,**(dict(keep=keep) if keep else {}))
    job.made(target)
    return Done(f'Made “{os.path.basename(target)}”, {plural(got["pages"],"page")}, in {nice(os.path.dirname(target))}. The originals are unchanged.',target)
TOGETHER=re.compile(r'(?i)\b(?:(?:one|a single|1) (?:big )?(?:pdf|file|document)|together|combine|merge|join)\b')
@tool('papers.pdf','turn each photo, Word file or text file into its own PDF. For one PDF out of several, use papers.join',effect=kit.CHANGE,says='Making a PDF')
def pdf(job,paths=(),to=''):
    wanted=[one(p) for p in paths]
    if not wanted:raise Refused('Which files?')
    if len(wanted)==1 or TOGETHER.search(job.words or ''):return join(job,wanted,to)
    targets=[beside(p,to,'.pdf') for p in wanted]
    job.undo(f'Made {plural(len(targets),"PDF")}','files.uncopy',dict(copies=targets,made=[]))
    for p,t in zip(wanted,targets):job.check();job.tell('Making a PDF of '+os.path.basename(p));hands.ask('join',paths=[p],to=t);job.made(t)
    return Done(f'Made {plural(len(targets),"PDF")} next to the originals.','\n'.join(targets))
