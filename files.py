"""Finding, sorting, renaming and clearing out files.

Nothing here replaces or deletes a file. A move never lands on an existing name, clearing out goes to the Trash after an
Allow, and every change is in the journal before it starts, so Undo works even if Flick stopped half way.
"""
import ctypes, errno, hashlib, json, os, re, shutil, stat, subprocess, sys, threading, time, unicodedata
from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
import kit
from kit import tool, Ask, Done, Refused, WINDOWS

MAC=sys.platform=='darwin'
KINDS={'Pictures':'jpg jpeg png heic heif gif webp tif tiff bmp raw cr2 cr3 nef arw dng svg psd avif',
       'Videos':'mov mp4 m4v avi mkv webm wmv mpg mpeg',
       'Music':'mp3 m4a wav aiff aif flac aac ogg caf',
       'Documents':'pdf doc docx pages rtf rtfd txt md odt epub tex',
       'Spreadsheets':'xls xlsx xlsm csv tsv numbers ods',
       'Presentations':'ppt pptx key odp',
       'Zip files':'zip rar 7z tar gz tgz bz2 xz',
       'Installers':'dmg pkg mpkg iso exe msi msix appx deb rpm',
       'Emails and calendars':'eml emlx msg ics vcf mbox'}
KIND={ext:name for name,exts in KINDS.items() for ext in exts.split()}
ALIAS={'photo':'Pictures','image':'Pictures','picture':'Pictures','screenshot':'Pictures','movie':'Videos','film':'Videos','video':'Videos','song':'Music','audio':'Music','music':'Music',
       'document':'Documents','doc':'Documents','letter':'Documents','spreadsheet':'Spreadsheets','sheet':'Spreadsheets','slide':'Presentations','presentation':'Presentations',
       'archive':'Zip files','zip':'Zip files','installer':'Installers','email':'Emails and calendars'}
# What people call a paper, and what is printed on it.
SAME=[set(line.split()) for line in ('lease tenancy rental','bill invoice statement','receipt invoice','resume cv curriculum','payslip salary payroll wages','licence license','insurance policy',
      'ticket booking itinerary reservation','flight itinerary boarding','homework assignment worksheet','doctor medical clinic','warranty guarantee','contract agreement','photo picture image img','will testament')]
def like(word,text):
    """This word, or another name for the same thing, is in the text."""
    return word in text or any(w in text for same in SAME if word in same or word.rstrip('s') in same for w in same)
LITTLE=set('a an the my our your of for from to in on and or with that this some any file files document documents doc paper papers thing stuff'.split()) # say nothing about which file
HOMES=set('Desktop Documents Downloads Movies Music Pictures Public Library Applications Videos AppData OneDrive Dropbox'.split())
READING=4 # seconds to spend looking inside files, newest first, when no name matches
UNFINISHED=re.compile(r'(?i)\.(?:crdownload|download|part|partial|opdownload|tmp)$')
# Folders that are really one thing. Going inside would take them apart.
PACKAGE=re.compile(r'(?i)\.(?:app|photoslibrary|musiclibrary|tvlibrary|bundle|framework|plugin|rtfd|pages|numbers|key|xcodeproj|playground|logicx|band|fcpbundle|imovielibrary|sparsebundle|scriv|lproj|aplibrary)$')
PROJECT=('.git','.svn','.hg','package.json','Cargo.toml','Makefile','pyproject.toml','Package.swift','.sln')
SKIP={'node_modules','__pycache__','venv','.venv','DerivedData','$RECYCLE.BIN','System Volume Information'}
DATALESS=0x40000000 # the contents are only in the cloud, and reading them would download them
MANY=20             # more than this many at once is shown first

def nice(path):
    """A path the way a person would say it."""
    h=kit.home()
    cloud=os.path.join(h,'Library/Mobile Documents/com~apple~CloudDocs')
    if path==h:return 'your home folder'
    for base,name in ((cloud,'iCloud Drive'),(h,'')):
        if path==base:return name
        if path.startswith(base+os.sep):return os.path.join(name,path[len(base)+1:])
    return path
def size(n):
    for unit in ('bytes','KB','MB','GB'):
        if n<1000 or unit=='GB':return f'{n:.0f} {unit}' if unit in ('bytes','KB') or n>=100 else f'{n:.1f} {unit}'
        n/=1000
def day(t):return time.strftime('%Y-%m-%d',time.localtime(t))
def plural(n,one,many=''):return f'{n:,} {one if n==1 else many or one+"s"}'
def ext(name):return os.path.splitext(name)[1][1:].lower()
def kind_of(name):return KIND.get(ext(name),'')
def kind_named(text):
    """'photos', 'pdf' or 'Pictures' as a test on a file name."""
    word=text.strip().lower().lstrip('.*').rstrip('.')
    if not word or word in ('file','files','any','all','everything'):return lambda name:True
    if word in KIND or re.fullmatch(r'[a-z0-9]{2,5}',word) and word not in ALIAS and word.rstrip('s') not in ALIAS and word.capitalize() not in KINDS:return lambda name:ext(name)==word
    if word.startswith('receipt') or word.startswith('invoice'):return lambda name:kind_of(name) in ('Documents','Pictures')
    group=next((k for k in KINDS if k.lower()==word),None) or ALIAS.get(word) or ALIAS.get(word.rstrip('s'))
    if not group:raise Refused(f'Use a kind such as pictures, videos, documents, spreadsheets, music or an ending such as pdf, not “{text}”.')
    if 'screenshot' in word:return lambda name:kind_of(name)==group and bool(re.match(r'(?i)(?:screen ?shot|screen recording|simulator screen|cleanshot)',name))
    return lambda name:kind_of(name)==group

def place(text,default=''):
    """The folder they mean. Only their own folders and drives, never the system's or an app's."""
    text=(text or default).strip().strip('"“”').replace('\\ ',' ')
    if not text:raise Refused('Which folder?')
    h=kit.home()
    known={'home':'','downloads':'Downloads','desktop':'Desktop','documents':'Documents','pictures':'Pictures','photos':'Pictures','movies':'Movies','videos':'Videos' if WINDOWS else 'Movies','music':'Music',
           'icloud':'Library/Mobile Documents/com~apple~CloudDocs','icloud drive':'Library/Mobile Documents/com~apple~CloudDocs'}
    word=re.sub(r'(?i)^(?:my |the )|(?: folder)$','',text).lower()
    if word in known:path=os.path.join(h,known[word])
    else:
        path=os.path.expanduser(text) if text[:1]=='~' and not os.environ.get('FLICK_HOME_FOLDER') else os.path.join(h,text[1:].lstrip('/')) if text[:1]=='~' else text
        if not os.path.isabs(path):
            tries=[os.path.join(h,path)]+[os.path.join(h,known[k],path) for k in ('documents','desktop','downloads','icloud')]
            path=next((t for t in tries if os.path.exists(t)),tries[0])
    path=os.path.normpath(path)
    allowed(path)
    return path
def allowed(path):
    """Refuse anywhere a change could break the computer or an app. Links are followed first, so none leads out."""
    real=os.path.realpath(path);h=os.path.realpath(kit.home())
    inside=real==h or real.startswith(h+os.sep)
    drive=re.match(r'/Volumes/[^/]+',real) if MAC else WINDOWS and re.match(r'(?i)[d-z]:\\',real)
    if not (inside or drive):raise Refused(f'{nice(path)} is outside your own folders, so Flick leaves it alone.')
    parts=real[len(h):].strip(os.sep).split(os.sep) if inside else real.split(os.sep)[3 if MAC else 1:]
    if inside and parts[:1] and parts[0] in ('Library','AppData') and not (parts[:3]==['Library','Mobile Documents','com~apple~CloudDocs'] or parts[:2]==['Library','CloudStorage']):
        raise Refused(f'{nice(path)} belongs to macOS and your apps, so Flick leaves it alone.')
    for part in parts:
        if part.startswith('.') and part not in ('.','..'):raise Refused(f'{nice(path)} is hidden because an app depends on it, so Flick leaves it alone.')
    for part in parts[:-1]:
        if PACKAGE.search(part):raise Refused(f'{nice(path)} is part of “{part}”, which has to stay in one piece.')
    return path
def cloud(path):
    """The service that copies this folder to other devices, if any."""
    real=os.path.realpath(path);h=os.path.realpath(kit.home())
    if '/Library/Mobile Documents/' in real+'/':return 'iCloud'
    found=re.search(r'/Library/CloudStorage/([A-Za-z]+)',real) or re.search(r'(?i)[\\/](OneDrive|Dropbox|Google Drive|Box)(?: - [^\\/]+)?(?:[\\/]|$)',real[len(h):])
    if found:return re.sub(r'(?<=[a-z])(?=[A-Z])',' ',found[1])
    if MAC and real[len(h):].split(os.sep)[1:2] in (['Desktop'],['Documents']) and os.path.isdir(os.path.join(h,'Library/Mobile Documents/com~apple~CloudDocs',real[len(h):].split(os.sep)[1])):return 'iCloud'
    return ''
def here(info):return not getattr(info,'st_flags',0)&DATALESS
def used(info):return info.st_blocks*512 if hasattr(info,'st_blocks') else info.st_size

def walk(root,job,deep=True,hidden=False):
    """Every ordinary file below a folder, as (path, stat). Packages count as one thing. Links are never followed.
    A programmer's project is skipped unless it was the folder asked for: its thousands of files are not anyone's papers."""
    todo=[root];seen=0;denied=0;disk=os.stat(root).st_dev
    while todo:
        folder=todo.pop()
        job.check()
        try:entries=list(os.scandir(folder))
        except (PermissionError,OSError):
            if folder==root:raise
            denied+=1;continue
        if folder!=root and any(e.name=='.git' for e in entries):continue
        for e in entries:
            if e.name[:1]=='.' and not hidden or e.name in SKIP or e.name in ('Icon\r','desktop.ini','Thumbs.db'):continue
            try:
                if e.is_symlink():continue
                if e.is_dir(follow_symlinks=False):
                    if deep and not PACKAGE.search(e.name) and not (folder==kit.home() and e.name in ('Library','AppData','Applications')) and (folder!=kit.home() or e.stat(follow_symlinks=False).st_dev==disk):todo.append(e.path)
                    continue
                if e.is_file(follow_symlinks=False):
                    seen+=1
                    if seen%4000==0:job.tell(f'Looked at {seen:,} files so far')
                    yield e.path,e.stat(follow_symlinks=False)
            except OSError:continue

def when(text,end=False):
    """A date they gave, as a time. Accepts 2026-12-01, 2026-12, 2026, or a number of days ago such as '7 days'."""
    text=str(text or '').strip().lower()
    if not text:return None
    back=re.fullmatch(r'(\d+)\s*(day|week|month|year)s?(?: ago)?',text)
    if back:return time.time()-int(back[1])*86400*dict(day=1,week=7,month=30.5,year=365.25)[back[2]]
    if text=='today':text=day(time.time())
    if text=='yesterday':text=day(time.time()-86400)
    found=re.fullmatch(r'(\d{4})(?:-(\d{1,2}))?(?:-(\d{1,2}))?',text)
    if not found:raise Refused('Give dates as 2026-12-31 or as “7 days”.')
    y,m,d=int(found[1]),int(found[2] or (12 if end else 1)),int(found[3] or 1)
    if end:
        if found[3]:d+=1
        else:m+=1
    try:return time.mktime((y,m,d,0,0,0,0,0,-1))
    except (OverflowError,ValueError):raise Refused('That date does not exist.')

# --- Looking ------------------------------------------------------------------------------------------------------

def spotlight(words,root,inside):
    """Paths macOS has indexed, by name or by what is written in them. It never prompts and takes a fraction of a second."""
    if not MAC or os.environ.get('FLICK_NO_INDEX'):return []
    clean=[re.sub(r'([\\"*\'])',r'\\\1',w) for w in words]
    test=lambda w:f'(kMDItemDisplayName == "*{w}*"cd'+(f' || kMDItemTextContent == "{w}*"cd' if inside else '')+')'
    try:out=subprocess.run(['/usr/bin/mdfind','-0','-onlyin',root,' && '.join(map(test,clean))],capture_output=True,timeout=8).stdout
    except (OSError,subprocess.SubprocessError):return []
    return [p.decode('utf-8','surrogateescape') for p in out.split(b'\0') if p]
def plain(text):return text.lower() if text.isascii() else ''.join(c for c in unicodedata.normalize('NFKD',text) if not unicodedata.combining(c)).casefold()

@tool('files.find','find files by name or by words written inside them, newest first. kind: pictures, pdf... after/before: 2026-12-01 or "7 days"',
      says=lambda a:'Looking for '+(f'“{a["words"]}”' if a.get('words') else 'files')+(f' in {os.path.basename(place(a["folder"])) or "your files"}' if a.get('folder') else ''))
def find(job,words='',folder='',kind='',after='',before='',bigger_mb=0,limit=30):
    root=place(folder,'home');fits=kind_named(kind);since,until=when(after),when(before,True)
    wanted=[plain(w) for w in re.findall(r'[^\s,"“”]+',words)];hits={};near={}
    wanted=[w for w in wanted if w not in LITTLE] or wanted
    if not (wanted or kind or after or before or bigger_mb):raise Refused('Say what to look for: words, a kind, a date or a size.')
    def take(path,info,score):
        name=os.path.basename(path)
        if not fits(name) or since and info.st_mtime<since or until and info.st_mtime>=until or bigger_mb and info.st_size<bigger_mb*1e6:return
        if score>hits.get(path,(-1,))[0]:hits[path]=(score,info)
    if wanted:
        for path in spotlight(wanted,root,True)[:4000]:
            job.check()
            rel=path[len(root):]
            if any(p[:1]=='.' or p in SKIP or PACKAGE.search(p) for p in rel.split(os.sep)[:-1] if p) or root==kit.home() and rel.split(os.sep)[1:2]==['Library'] and 'com~apple~CloudDocs' not in rel:continue
            try:info=os.lstat(path)
            except OSError:continue
            if stat.S_ISREG(info.st_mode) or PACKAGE.search(path) and not path.endswith('.app'):take(path,info,2 if all(w in plain(os.path.basename(path)) for w in wanted) else 1)
    seen=[]
    if folder or not hits:
        # The index can be off, or behind. Names are always checked for real in a folder they named.
        for path,info in walk(root,job):
            seen.append((path,info));name=plain(os.path.basename(path))
            some=sum(like(w,name) for w in wanted)
            if some==len(wanted):take(path,info,2)
            elif some:near[path]=(some,info)
    if wanted and not hits:
        # Nothing by name, and the index had nothing either. Read what is likely: recent papers, a few hundred at most.
        import papers
        unread=0;enough=time.monotonic()+READING
        likely=sorted(((i.st_mtime,p,i) for p,i in seen if papers.readable(p) and fits(os.path.basename(p)) and here(i) and i.st_size<3e7),reverse=True)
        for scan,rows in ((False,[r for r in likely if kind_of(r[1])!='Pictures'][:400]),(True,[r for r in likely if kind_of(r[1])=='Pictures' or ext(r[1])=='pdf'][:40])):
            if hits or not rows:continue
            job.tell(f'Reading inside {plural(len(rows),"file")}')
            step=6 if scan else 24
            for start in range(0,len(rows),step):
                job.check();part=rows[start:start+step]
                if hits or time.monotonic()>enough:unread+=len(rows)-start;break
                for (_,path,info),got in zip(part,papers.read([p for _,p,_ in part],3,scan)):
                    text=plain(got.get('text',''))
                    some=sum(like(w,text) for w in wanted)
                    if some==len(wanted):take(path,info,1)
                    elif some>near.get(path,(0,))[0]:near[path]=(some,info)
    if not hits:
        said=f'Nothing found in {nice(root)}'+(f' for “{words}”' if words else '')+'.'
        if wanted and unread:said+=f' {plural(unread,"older file")} not looked inside. Name a folder or a kind to look further.'
        if since or until:
            wider=find(job,words,folder,kind,'','',bigger_mb,limit)
            return said if wider.startswith('Nothing') else 'Nothing from that time. From any time: '+wider
        if wanted and kind:
            # Few people know what kind of file a thing is, so the wrong kind is no reason to say it isn't there.
            wider=find(job,words,folder,'',after,before,bigger_mb,limit)
            if not wider.startswith('Nothing'):return 'None of that kind. Other kinds: '+wider
        best=sorted(((n,i.st_mtime,p) for p,(n,i) in near.items() if fits(os.path.basename(p))),reverse=True)[:8]
        return said+(f' Closest, with only some of the words:\n'+'\n'.join(f'{p} | {n} of {len(wanted)} words | changed {day(t)}' for n,t,p in best) if best else ' Try fewer words, or ones the file itself would use.')
    rows=sorted(hits.items(),key=lambda h:(-h[1][0],-h[1][1].st_mtime))
    job.tell(f'Found {plural(len(rows),"file")}')
    limit=max(1,min(200,limit))
    return f'{plural(len(rows),"file")} found'+(f', the best {limit} shown' if len(rows)>limit else '')+':\n'+'\n'.join(
        f'{path} | {size(info.st_size)} | changed {day(info.st_mtime)}'+('' if here(info) else ' | only in the cloud')+('' if score==2 or not wanted else ' | the words are inside it') for path,(score,info) in rows[:limit])

@tool('files.look','what is in a folder: how many of each kind, sizes, dates and names',says=lambda a:'Looking through '+(os.path.basename(place(a['folder'])) or 'your files'))
def look(job,folder):
    root=place(folder)
    if not os.path.isdir(root):raise Refused(f'There is no folder {nice(root)}.')
    kinds=Counter();sizes=Counter();names=[];folders=[];oldest=None;total=0
    for e in sorted(os.scandir(root),key=lambda e:e.name.casefold()):
        if e.name[:1]=='.' or e.is_symlink():continue
        info=e.stat(follow_symlinks=False)
        if e.is_dir() and not PACKAGE.search(e.name):folders.append(e.name);continue
        k=kind_of(e.name) or 'Other';kinds[k]+=1;sizes[k]+=info.st_size;total+=info.st_size;names.append((info.st_mtime,e.name,info.st_size))
        oldest=min(oldest or info.st_mtime,info.st_mtime)
    if not names and not folders:return f'{nice(root)} is empty.'
    names.sort(reverse=True);where=cloud(root)
    job.tell(f'{plural(len(names),"file")} and {plural(len(folders),"folder")} in {os.path.basename(root)}')
    return '\n'.join(filter(None,[f'{root}: {plural(len(names),"file")}, {size(total)}'+(f', the oldest from {day(oldest)}' if oldest else ''),
        'Kinds: '+', '.join(f'{k} {n} ({size(sizes[k])})' for k,n in kinds.most_common()) if kinds else '',
        'Folders: '+', '.join(folders[:60])+(f' and {len(folders)-60} more' if len(folders)>60 else '') if folders else '',
        f'{where} copies this folder to their other devices.' if where else '',
        'Newest files:\n'+'\n'.join(f'{n} | {size(s)} | {day(t)}' for t,n,s in names[:80])+(f'\n... and {len(names)-80} more' if len(names)>80 else '') if names else '']))

def fingerprint(path,head=False):
    h=hashlib.blake2b(digest_size=16)
    with open(path,'rb',buffering=0) as f:
        if head:h.update(f.read(65536));return h.digest()
        while block:=f.read(1<<20):h.update(block)
    return h.digest()
COPY=re.compile(r'(?i)(?: copy(?: \d+)?| ?\(\d+\)| \d+|-copy|_copy)$')
def copies(root,job,fits):
    """Groups of files with exactly the same contents, the one to keep first."""
    by_size=defaultdict(list);skipped=0
    for path,info in walk(root,job):
        if info.st_size and fits(os.path.basename(path)):
            if here(info):by_size[info.st_size].append((path,info))
            else:skipped+=1
    groups=[]
    def split(rows,head):
        found=defaultdict(list)
        for path,info in rows:
            job.check()
            try:found[fingerprint(path,head)].append((path,info))
            except OSError:continue
        return [g for g in found.values() if len(g)>1]
    likely=[rows for rows in by_size.values() if len(rows)>1]
    job.tell(f'Comparing {plural(sum(map(len,likely)),"file")}' if likely else 'No two files are alike')
    def settle(rows):
        # The same file under two names is not a copy and frees nothing.
        rows=list({(i.st_dev,i.st_ino):(p,i) for p,i in reversed(rows)}.values()) if not WINDOWS else rows
        out=[]
        for g in split(rows,True) if len(rows)>1 else []:out+=split(g,False) if g[0][1].st_size>65536 else [g]
        return out
    with ThreadPoolExecutor(min(8,os.cpu_count() or 4)) as pool:
        for found in pool.map(settle,likely):groups+=found
    for g in groups:g.sort(key=lambda r:(bool(COPY.search(os.path.splitext(os.path.basename(r[0]))[0])),r[1].st_mtime,len(r[0]),r[0]))
    groups.sort(key=lambda g:-g[0][1].st_size*(len(g)-1))
    return groups,skipped

@tool('files.copies','find files that are exact copies of each other',says=lambda a:'Looking for copies in '+(os.path.basename(place(a.get('folder'),'home')) or 'your files'))
def same(job,folder='',kind=''):
    root=place(folder,'home');groups,skipped=copies(root,job,kind_named(kind))
    note=f'\n{plural(skipped,"file")} only in the cloud were not compared.' if skipped else ''
    if not groups:return f'No exact copies in {nice(root)}.'+note
    extra=sum(len(g)-1 for g in groups);waste=sum(g[0][1].st_size*(len(g)-1) for g in groups)
    job.tell(f'Found {plural(extra,"extra copy","extra copies")}, {size(waste)}')
    return f'{plural(extra,"extra copy","extra copies")} of {plural(len(groups),"file")} in {nice(root)}, {size(waste)} in all. files.clear_copies keeps the first of each.'+note+'\n'+'\n'.join(
        f'{size(g[0][1].st_size)}: keep {g[0][0]} | copies: '+' ; '.join(p for p,_ in g[1:6])+(f' and {len(g)-6} more' if len(g)>6 else '') for g in groups[:25])

@tool('files.space','what is taking up room: free space, biggest folders and files, old downloads, the Trash',says='Checking what is using your storage')
def space(job,folder=''):
    root=place(folder,'home');h=kit.home();disk=shutil.disk_usage(root);totals=Counter();big=[];old=[0,0];seen=set();recent=time.time()-90*86400
    downloads=os.path.join(h,'Downloads')+os.sep
    def fast(tops):
        """The same, several times quicker, from the small program in `sizes`. None when it isn't there or fails."""
        here_=os.path.dirname(os.path.realpath(__file__));helper=next((p for p in (os.path.join(here_,'sizes'),os.path.join(here_,'runtime/build/blood/sizes')) if os.path.isfile(p)),'')
        if not helper or not tops:return None
        run=subprocess.Popen([helper,str(int(2e8)),str(int(recent)),*(p for _,p in tops)],stdout=subprocess.PIPE,stderr=subprocess.DEVNULL)
        while True:
            try:out,_=run.communicate(timeout=.2);break
            except subprocess.TimeoutExpired:
                if job.stopped():run.kill();run.communicate();job.check()
        sums={};found=[[] for _ in tops]
        try:
            for record in out.split(b'\0')[:-1]:
                kind,*rest=record.split(b'\t',3 if record[:1]==b'F' else 4)
                if kind==b'F':found[0].append((int(rest[0]),os.fsdecode(rest[2]),int(rest[1])))
                else:sums[int(rest[0])]=list(map(int,rest[1:]))
        except (ValueError,IndexError):return None
        if run.returncode or len(sums)!=len(tops):return None
        for i,(_,p) in enumerate(tops):
            if p+os.sep==downloads:old[:]=sums[i][1:]
        return [(sums[i][0],found[i]) for i in range(len(tops))]
    def measure(top):
        """A folder's size on this disk, and its largest files."""
        sum_=0;found=[]
        todo=[top]
        while todo:
            job.check()
            try:entries=list(os.scandir(todo.pop()))
            except OSError:continue
            for e in entries:
                try:
                    if e.is_symlink():continue
                    if e.is_dir(follow_symlinks=False):todo.append(e.path);continue
                    info=e.stat(follow_symlinks=False);n=used(info);sum_+=n
                    if n>2e8:found.append((n,e.path,info.st_mtime))
                    if e.path.startswith(downloads) and info.st_mtime<recent:old[0]+=1;old[1]+=n
                except OSError:continue
        return sum_,found
    tops=[]
    for e in os.scandir(root):
        if e.is_symlink():continue
        if e.is_dir(follow_symlinks=False):
            if e.stat(follow_symlinks=False).st_dev!=os.stat(root).st_dev:continue # another disk that only shows up here
            if root==h and e.name in ('Library','AppData'):
                try:tops+=[(os.path.join(e.name,s.name),s.path) for s in os.scandir(e.path) if s.is_dir(follow_symlinks=False)]
                except OSError:pass
            else:tops.append((e.name,e.path))
        else:
            try:totals['loose files']+=used(e.stat(follow_symlinks=False))
            except OSError:pass
    with ThreadPoolExecutor(8) as pool:
        for (name,_),(total,found) in zip(tops,fast(tops) or pool.map(lambda t:measure(t[1]),tops)):
            totals[name]+=total;big+=found
            if total>5e9:job.tell(f'{name} uses {size(total)}')
    big=[b for b in sorted(big,reverse=True) if not (b[1].startswith(os.path.join(h,'Library')) and 'CloudDocs' not in b[1])][:15]
    job.tell(f'{size(disk.free)} free of {size(disk.total)}')
    trash=totals.get('.Trash',0)
    return '\n'.join(filter(None,[f'{size(disk.free)} free of {size(disk.total)} on this disk.',
        f'Biggest in {nice(root)}: '+', '.join(f'{n} {size(s)}' for n,s in totals.most_common(14) if s>1e7),
        f'The Trash holds {size(trash)}. Emptying it is what frees the room.' if trash>1e7 else '',
        f'Downloads has {plural(old[0],"file")} not changed for 90 days, {size(old[1])}.' if old[0] else '',
        'Biggest files of theirs:\n'+'\n'.join(f'{p} | {size(n)} | changed {day(t)}' for n,p,t in big) if big else '',
        'Folders inside Library belong to macOS and apps: free them from inside the app, never by hand.' if root==h else '']))

# --- Changing -----------------------------------------------------------------------------------------------------

def free_name(path,taken=()):
    """The same name, or the next one that isn't in use."""
    if not os.path.lexists(path) and path.casefold() not in taken:return path
    stem,end=os.path.splitext(path)
    for n in range(2,10000):
        next_=f'{stem} {n}{end}'
        if not os.path.lexists(next_) and next_.casefold() not in taken:return next_
    raise Refused('There are too many files with that name.')
class Copied(Refused):
    """A folder on another disk. It can't be compared in one look, so the original is never removed."""
def carry(src,dst):
    """Move one file without ever landing on another."""
    if os.path.lexists(dst) and not (src.casefold()==dst.casefold() and os.path.samefile(src,dst)):raise FileExistsError(errno.EEXIST,'already there',dst)
    try:
        if MAC and src.casefold()!=dst.casefold():
            # Refused by the disk itself if something took the name in the meantime.
            if ctypes.CDLL(None,use_errno=True).renamex_np(os.fsencode(src),os.fsencode(dst),4)==0:return
            code=ctypes.get_errno()
            if code not in (errno.EXDEV,errno.ENOTSUP,errno.EINVAL):raise OSError(code,os.strerror(code),src)
            if code==errno.EXDEV:raise OSError(code,'another disk',src)
        os.rename(src,dst)
    except OSError as problem:
        if problem.errno!=errno.EXDEV and getattr(problem,'winerror',0)!=17:raise
        # Another disk. The original goes only once the copy is known to be the same.
        duplicate(src,dst)
        if os.path.isdir(src):raise Copied(os.path.basename(src))
        os.unlink(src)
def duplicate(src,dst):
    part=dst+'.flick-part'
    if MAC:subprocess.run(['/usr/bin/ditto',src,part],check=True,capture_output=True)
    elif os.path.isdir(src):shutil.copytree(src,part)
    else:shutil.copy2(src,part)
    if os.path.isfile(src) and fingerprint(src)!=fingerprint(part):
        os.unlink(part);raise OSError(errno.EIO,'the copy did not match',src)
    if os.path.lexists(dst):raise FileExistsError(errno.EEXIST,'already there',dst)
    os.rename(part,dst)
def mark(path):
    info=os.lstat(path);return [info.st_ino,info.st_size,info.st_mtime_ns]
def moved_here(path,ino,length,stamp=0):
    """Whether this is the file that was moved. On another disk it has a new number, but still its size and time."""
    now=os.lstat(path)
    return now.st_ino==ino or now.st_size==length and (not stamp or abs(now.st_mtime_ns-stamp)<=2_000_000_000)
def look_of(path):
    """How a file or folder that Flick made looks, to tell later whether someone has worked on it since."""
    rows=[path] if not os.path.isdir(path) or os.path.islink(path) else [os.path.join(d,f) for d,_,fs in os.walk(path) for f in fs if f!='.DS_Store']
    seen=[(os.path.relpath(p,path),i.st_size,i.st_mtime_ns) for p in sorted(rows) for i in [os.lstat(p)]]
    return [os.lstat(path).st_ino,hashlib.sha256(json.dumps(seen).encode()).hexdigest()]
def missing_folders(folder):
    """The folders that have to be made for this one to be there, outermost first."""
    out=[]
    while not os.path.isdir(folder):
        if os.path.lexists(folder):raise Refused(f'There is already a file called “{os.path.basename(folder)}”, so no folder can have that name.')
        above=os.path.dirname(folder)
        if above==folder:raise Refused(f'The drive {folder} isn’t there. Connect it, or choose another folder.')
        out.insert(0,folder);folder=above
    return out

def main_folder(path):
    real=os.path.realpath(path);return os.path.dirname(real)==os.path.realpath(kit.home()) and os.path.basename(real) in HOMES
def movable(path):
    """Why this one stays where it is, or ''."""
    name=os.path.basename(path)
    if name[:1]=='.' or name in ('Icon\r','desktop.ini'):return 'hidden'
    if UNFINISHED.search(name):return 'still downloading'
    if os.path.islink(path):return 'a link'
    if main_folder(path):return 'a main folder of this computer'
    if getattr(os.lstat(path),'st_flags',0)&(stat.UF_IMMUTABLE|stat.SF_IMMUTABLE):return 'locked'
    return ''
def transfer(job,title,pairs,question='',lines=(),always=False,folder=''):
    """Move files as one change with one Undo. Large or shared changes are shown first."""
    taken=set();plan=[];left=Counter()
    for src,dst in pairs:
        if os.path.normpath(src)==os.path.normpath(dst):continue
        allowed(src);allowed(os.path.dirname(dst))
        reason=movable(src)
        if reason:left[reason]+=1;continue
        dst=dst if src.casefold()==dst.casefold() else free_name(dst,taken)
        if dst.startswith(src+os.sep):raise Refused(f'“{os.path.basename(src)}” can’t go inside itself.')
        taken.add(dst.casefold());plan.append((src,dst))
    aside='; '.join(f'{n} left alone, {why}' for why,n in left.items())
    if not plan:raise Refused('Nothing there needs moving.'+(f' {aside}.' if aside else ''))
    service=cloud(folder or os.path.dirname(plan[0][0]))
    def go(job):
        made=[]
        for d in sorted({os.path.dirname(dst) for _,dst in plan},key=len):made+=[m for m in missing_folders(d) if m not in made]
        # Written first. Undo compares each file with this, so it is right however far the move got.
        job.undo(title,'files.back',dict(moves=[[s,d,*mark(s)] for s,d in plan],made=made))
        for d in made:os.makedirs(d,exist_ok=True)
        done=0;failed=[];both=[]
        for i,(src,dst) in enumerate(plan):
            job.check()
            was=os.lstat(src).st_ino if os.path.lexists(src) else 0
            try:
                carry(src,dst);done+=1
                if os.lstat(dst).st_ino!=was:job.made(dst) # it is on another disk, where only this says that it is the same file
            except Copied as problem:job.made(dst);both.append(str(problem))
            except (OSError,Refused) as problem:failed.append(f'{os.path.basename(src)} ({problem.strerror if isinstance(problem,OSError) else problem})')
            if i%50==49:job.tell(f'Moved {done:,} of {len(plan):,}')
        # What the disk says now, not what was asked of it.
        landed=sum(os.path.lexists(d) for _,d in plan)-len(both)
        copied='“'+'”, “'.join(both[:4])+f'” {"is" if len(both)==1 else "are"} copied, not moved: that folder is on another disk, so the original is still where it was.' if both else ''
        if both and not landed:return Done(copied+(' These could not be moved: '+'; '.join(failed[:4])+'.' if failed else ''))
        if not landed:
            for d in reversed(made):
                try:os.rmdir(d)
                except OSError:pass
            raise Refused('Nothing could be moved: '+'; '.join(failed[:5]))
        said=title+'.' if not failed and not both else f'Moved {landed:,} of {len(plan):,}.'+(' '+copied if copied else '')+(' These stayed: '+'; '.join(failed[:4])+'.' if failed else '')
        return Done(said+(f' {aside.capitalize()}.' if aside else ''),'\n'.join(f'{s} -> {d}' for s,d in plan[:12])+(f'\n... and {len(plan)-12} more' if len(plan)>12 else ''))
    if always or len(plan)>MANY or service:
        return Ask(question or title.replace('Moved','Move').replace('Sorted','Sort').replace('Renamed','Rename')+'?',go,list(lines)+([f'{service} will move them on your other devices too'] if service else [])+([aside.capitalize()] if aside else [])+['Nothing is deleted, and you can undo it'])
    return go(job)

@tool('files.back','',effect=kit.CHANGE,says='Putting files back')
def back(job,moves=(),made=()):
    returned=0;lost=[];untouched=0
    for src,dst,*was in reversed(list(moves)):
        job.check()
        if not os.path.lexists(dst):
            if os.path.lexists(src):untouched+=1
            else:lost.append(os.path.basename(dst))
            continue
        # Something else may have taken either name since.
        mine=job.proof.get(dst);now=os.lstat(dst).st_ino
        if os.path.lexists(src) and os.lstat(src).st_ino==was[0]!=now:
            # The original never left. What is there goes only if Flick put it there and nobody has touched it.
            if not mine:untouched+=1
            elif look_of(dst)==mine:discard([dst]);returned+=1
            else:lost.append(os.path.basename(dst))
            continue
        if not (mine and mine[0]==now or moved_here(dst,*was)):lost.append(os.path.basename(dst));continue
        try:
            os.makedirs(os.path.dirname(src),exist_ok=True)
            carry(dst,src if src.casefold()==dst.casefold() else free_name(src));returned+=1
        except OSError:lost.append(os.path.basename(dst))
    for d in reversed(list(made)):
        try:
            if os.listdir(d)==['.DS_Store']:os.unlink(os.path.join(d,'.DS_Store'))
            os.rmdir(d)
        except OSError:pass # not empty, so it stays
    if not returned and lost:raise Refused('Those files have moved again since, so they were left where they are: '+', '.join(lost[:5])+'.')
    if not returned:return Done('Nothing had moved, so there was nothing to put back.')
    return Done(f'Put {plural(returned,"file")} back.'+(f' {plural(len(lost),"file")} had changed since and stayed: '+', '.join(lost[:4])+'.' if lost else ''))

@tool('files.sort','tidy the loose files of one folder into folders. by: kind, year or month. Or groups: {"Folder name": ["file", ...]} for any other arrangement',effect=kit.CHANGE,
      says=lambda a:'Working out where everything goes in '+(os.path.basename(place(a['folder'])) or 'your files'))
def sort(job,folder,by='kind',groups=''):
    root=place(folder)
    if not os.path.isdir(root):raise Refused(f'There is no folder {nice(root)}.')
    if root==kit.home():raise Refused('Choose a folder inside your home folder, such as Downloads.')
    if any(os.path.exists(os.path.join(root,p)) for p in PROJECT):raise Refused(f'{nice(root)} looks like a software project. Moving its files would break it.')
    pairs=[];target=Counter()
    if groups:
        try:wanted=json.loads(groups) if isinstance(groups,str) else groups
        except ValueError:raise Refused('groups should be a JSON object of folder names, each with a list of files.')
        if not isinstance(wanted,dict):raise Refused('groups should be a JSON object of folder names, each with a list of files.')
        missing=[]
        for name,files in wanted.items():
            name=clean(name)
            for f in files if isinstance(files,list) else [files]:
                src=os.path.join(root,os.path.basename(str(f)))
                if not os.path.lexists(src):missing.append(str(f));continue
                pairs.append((src,os.path.join(root,name,os.path.basename(src))));target[name]+=1
        if missing:raise Refused('These are not in that folder: '+', '.join(missing[:8])+'. Use the exact names from files.look.')
    else:
        if by not in ('kind','year','month'):raise Refused('by can be kind, year or month. For anything else, give groups.')
        for e in os.scandir(root):
            if e.is_symlink() or e.name[:1]=='.' or e.is_dir() and not PACKAGE.search(e.name):continue
            if by=='kind':name=kind_of(e.name)
            else:name=time.strftime('%Y' if by=='year' else '%Y-%m',time.localtime(taken_at(e.path,e.stat())))
            if name:pairs.append((e.path,os.path.join(root,name,e.name)));target[name]+=1
    if not pairs:return Done(f'{nice(root)} has no loose files to sort.')
    names=[f'{n} · {c:,}' for n,c in target.most_common()]
    return transfer(job,f'Sorted {plural(len(pairs),"file")} in {os.path.basename(root)} into {plural(len(target),"folder")}',pairs,
                    f'Sort {plural(len(pairs),"file")} in {os.path.basename(root)} into {plural(len(target),"folder")}?',[' , '.join(names[:8]).replace(' , ',', ')],folder=root)
def taken_at(path,info):
    """When a photo was taken if its name says so, otherwise when the file was made."""
    found=re.search(r'(?<!\d)(20\d\d|19\d\d)[-_.]?(0[1-9]|1[0-2])[-_.]?(0[1-9]|[12]\d|3[01])(?!\d)',os.path.basename(path))
    if found:return time.mktime((int(found[1]),int(found[2]),int(found[3]),12,0,0,0,0,-1))
    return min(getattr(info,'st_birthtime',info.st_mtime),info.st_mtime)
def clean(name):
    """A name any computer accepts."""
    name=re.sub(r'[\x00-\x1f/\\:*?"<>|]+','-',str(name)).strip(' .')
    if not name or len(name.encode())>240:raise Refused('That name can’t be used.')
    return name

@tool('files.folder','make a new empty folder. name: what to call it. inside: Desktop, Documents, Downloads or a path, Desktop when they said nowhere',effect=kit.CHANGE,says='Making the folder')
def folder(job,name='',inside='desktop'):
    name=' '.join(str(name).split()).strip('"“”')
    if not name:raise Refused('What should the folder be called?')
    if re.search(r'[/\\:*?"<>|]|^\.',name):raise Refused(f'“{name}” can’t be the name of a folder.')
    path=os.path.join(place(str(inside),'desktop'),name);allowed(path);where=nice(os.path.dirname(path))
    if os.path.isdir(path):return Done(f'There is already a folder called “{name}” in {where}, so nothing was changed.',path)
    if os.path.lexists(path):raise Refused(f'There is already a file called “{name}” in {where}.')
    job.undo(f'Made the folder “{name}” in {where}','files.uncopy',dict(copies=[path],made=[]))
    try:os.makedirs(path)
    except OSError as e:raise Refused(f'The folder could not be made in {where}: {e.strerror}.')
    job.made(path)
    return Done(f'Made the folder “{name}” in {where}.',path)

@tool('files.move','move files to a folder, making it if needed',effect=kit.CHANGE,says=lambda a:'Moving files to '+os.path.basename(place(a['to'])))
def move(job,paths=(),to=''):
    folder=place(to);sources=[exact(p) for p in paths]
    if not sources:raise Refused('Which files?')
    return transfer(job,f'Moved {plural(len(sources),"file") if len(sources)>1 else "“"+os.path.basename(sources[0])+"”"} to {nice(folder)}',[(s,os.path.join(folder,os.path.basename(s))) for s in sources],folder=folder)
def exact(path):
    path=place(str(path))
    if not os.path.lexists(path):raise Refused(f'{nice(path)} is not there. Use files.find for its exact path.')
    return path

@tool('files.gather','copy files into one folder and leave the originals where they are',effect=kit.CHANGE,says='Gathering copies')
def gather(job,paths=(),to=''):
    folder=place(to);sources=[exact(p) for p in paths]
    if not sources:raise Refused('Which files?')
    fresh=missing_folders(folder);taken=set();plan=[]
    for s in sources:
        t=free_name(os.path.join(folder,os.path.basename(s)),taken);taken.add(t.casefold());plan.append((s,t))
    job.undo(f'Copied {plural(len(plan),"file")} to {nice(folder)}','files.uncopy',dict(copies=[t for _,t in plan],made=fresh))
    os.makedirs(folder,exist_ok=True)
    for s,t in plan:
        job.check();job.tell('Copying '+os.path.basename(s));duplicate(s,t);job.made(t)
    return Done(f'Copied {plural(len(plan),"file")} to {nice(folder)}. The originals are where they were.','\n'.join(t for _,t in plan[:20]))
@tool('files.uncopy','',effect=kit.CHANGE,says='Taking the copies away')
def uncopy(job,copies=(),made=()):
    there=[c for c in copies if os.path.lexists(c)]
    # Only what Flick put there, as it left it. What someone has worked on since, or put there themselves, is theirs.
    left=[c for c in there if job.proof.get(c) and job.proof[c]==look_of(c)];theirs=[c for c in there if c not in left]
    stays=f'{plural(len(theirs),"file")} may have changed since and stayed: '+', '.join(map(os.path.basename,theirs[:4]))+'.' if theirs else ''
    if theirs and not left:raise Refused('Nothing was taken away. '+stays)
    if left:
        discard(left);stuck=[c for c in left if os.path.lexists(c)]
        if stuck:raise Refused(f'“{os.path.basename(stuck[0])}” couldn’t be moved to the {bin_name()}. It may be locked or in use.')
    for d in reversed(list(made)):
        try:os.rmdir(d)
        except OSError:pass
    return Done((f'“{os.path.basename(left[0])}” is' if len(left)==1 else f'The {plural(len(left),"new file")} are' if left else 'They were already gone, so nothing is')+f' in the {bin_name()} now.'+(' '+stays if stays else '') if left else 'It was already gone.')

@tool('files.rename','rename files. pattern may use {name} {n} {date}, and the ending is kept. Or replace: "old" with: "new" in names',effect=kit.CHANGE,says='Working out the new names')
def rename(job,paths=(),pattern='',replace='',with_='',folder='',kind='',start=1,**more):
    with_=more.get('with',with_)
    if set(more)-{'with'}:raise Refused('files.rename takes paths or folder, kind, pattern, start, replace and with.')
    if paths:sources=[exact(p) for p in paths]
    else:
        root=place(folder);fits=kind_named(kind)
        rows=[(taken_at(e.path,e.stat()),e.path) for e in os.scandir(root) if not e.is_symlink() and e.is_file() and e.name[:1]!='.' and fits(e.name)]
        sources=[p for _,p in sorted(rows)]
    if not sources:raise Refused('There are no files to rename there.')
    if not pattern and not replace:raise Refused('Give a pattern or the words to replace.')
    if pattern and '{n' not in pattern and '{name}' not in pattern and len(sources)>1:pattern+=' {n}'
    digits=max(2,len(str(len(sources)+start-1)));pairs=[];new=set()
    for i,src in enumerate(sources):
        base=os.path.basename(src);stem,end=os.path.splitext(base)
        if pattern:
            stem=re.sub(r'\{(name|n|date)(?::0?(\d))?\}',lambda m:stem if m[1]=='name' else day(taken_at(src,os.lstat(src))) if m[1]=='date' else str(start+i).zfill(int(m[2]) if m[2] else digits if len(sources)>1 else 1),pattern)
            if end and stem.lower().endswith(end.lower()):stem=stem[:-len(end)]
        else:stem=re.sub(re.escape(replace),lambda m:with_,stem,flags=re.I)
        pairs.append((src,os.path.join(os.path.dirname(src),clean(stem+end))))
    changed=[(s,d) for s,d in pairs if s!=d]
    if not changed:return Done('Those names are already like that.')
    return transfer(job,f'Renamed {plural(len(changed),"file")}' if len(changed)>1 else f'Renamed it to “{os.path.basename(changed[0][1])}”',changed,f'Rename {plural(len(changed),"file")}?',
                    [f'{os.path.basename(s)} → {os.path.basename(d)}' for s,d in changed[:3]],folder=os.path.dirname(changed[0][0]))

def discard(paths):
    """Into the Trash. Returns where each one is now, or '' where the computer doesn't say."""
    test=os.environ.get('FLICK_TRASH')
    if test:
        out=[]
        for p in paths:t=free_name(os.path.join(test,os.path.basename(p)));carry(p,t);out.append(t)
        return out
    if WINDOWS:
        script='Add-Type -AssemblyName Microsoft.VisualBasic;$input|%{if(Test-Path -LiteralPath $_ -PathType Container){[Microsoft.VisualBasic.FileIO.FileSystem]::DeleteDirectory($_,"OnlyErrorDialogs","SendToRecycleBin")}else{[Microsoft.VisualBasic.FileIO.FileSystem]::DeleteFile($_,"OnlyErrorDialogs","SendToRecycleBin")}}'
        subprocess.run(['powershell','-NoProfile','-NonInteractive','-Command','[Console]::InputEncoding=[Text.Encoding]::UTF8;'+script],input='\n'.join(paths),text=True,encoding='utf-8',check=True,capture_output=True,timeout=120)
        return ['']*len(paths)
    import hands
    return hands.trash(paths)
def bin_name():return 'Recycle Bin' if WINDOWS else 'Trash'
def throw(job,title,paths,question,lines,still=None):
    """title takes the number of files. still: whether one may go now, looked at again after the person's yes."""
    for p in paths:
        allowed(p)
        if os.path.realpath(p)==os.path.realpath(kit.home()) or main_folder(p):raise Refused(f'{nice(p)} is one of your main folders, so Flick never throws it away.')
    service=cloud(paths[0]);total=0
    for p in paths:
        try:total+=used(os.lstat(p)) if not os.path.isdir(p) else 0
        except OSError:pass
    def go(job):
        ready=[p for p in paths if os.path.lexists(p) and (not still or still(p))];spared=len(paths)-len(ready) if still else 0
        if spared and not ready:raise Refused('Nothing was thrown away. Those files have changed since Flick compared them.')
        marks=[(p,*mark(p)) for p in ready]
        where=discard([m[0] for m in marks])
        gone=[m for m in marks if not os.path.lexists(m[0])]
        if not gone:raise Refused('Nothing was thrown away. The files may be locked or in use.')
        kept=[[m[0],w,*m[1:]] for m,w in zip(marks,where) if w];name=title(len(gone))
        if kept:job.undo(name,'files.back',dict(moves=kept,made=[]))
        return Done(name+'.'+(f' {plural(spared,"file")} had changed since Flick compared them and stayed.' if spared else '')+('' if len(gone)==len(marks) else f' {plural(len(marks)-len(gone),"file")} could not be moved.')+(f' {size(total)} is free once the {bin_name()} is emptied.' if total>1e8 else ''))
    return Ask(question,go,lines+([f'{service} removes them from your other devices too'] if service else [])+[f'They stay in the {bin_name()} until you empty it'])

@tool('files.trash','move files to the Trash. Flick shows them and asks first',effect=kit.CHANGE,says='Checking those files')
def trash(job,paths=()):
    sources=[exact(p) for p in paths]
    if not sources:raise Refused('Which files?')
    names=[os.path.basename(s) for s in sources];what=f'“{names[0]}”' if len(names)==1 else plural(len(names),'file')
    return throw(job,lambda n:f'Moved {what if n==len(sources) else plural(n,"file")} to the {bin_name()}',sources,f'Move {what} to the {bin_name()}?',[', '.join(names[:6])+(f' and {len(names)-6} more' if len(names)>6 else '')] if len(names)>1 else [])

@tool('files.clear_copies','keep one of each file and move its exact copies to the Trash. Flick asks first',effect=kit.CHANGE,says='Looking for copies')
def clear_copies(job,folder='',kind=''):
    root=place(folder,'home');groups,_=copies(root,job,kind_named(kind))
    extra=[p for g in groups for p,_ in g[1:] if not in_project(p,root)]
    if not extra:return Done(f'There are no exact copies in {nice(root)}.')
    keeper={p:g[0][0] for g in groups for p,_ in g[1:]}
    def still(p):
        try:return not os.path.samefile(p,keeper[p]) and fingerprint(p)==fingerprint(keeper[p])
        except OSError:return False
    waste=sum(g[0][1].st_size*(len(g)-1) for g in groups)
    return throw(job,lambda n:f'Moved {plural(n,"copy","copies")} to the {bin_name()}',extra,f'Move {plural(len(extra),"extra copy","extra copies")} ({size(waste)}) to the {bin_name()}?',['One of each stays: '+', '.join(os.path.basename(g[0][0]) for g in groups[:4])+(' …' if len(groups)>4 else '')],still)
def in_project(path,root):
    folder=os.path.dirname(path)
    while len(folder)>=len(root):
        if any(os.path.exists(os.path.join(folder,p)) for p in PROJECT):return True
        folder=os.path.dirname(folder)
    return False
