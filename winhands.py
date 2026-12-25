"""What the native helper does on a Mac (Hands.swift), for Windows: read papers, fill in forms and make PDFs.

PDFs go through PDFium, the engine inside Chrome, which Flick fetches once and checks. Words in pictures come from Windows'
own reader, through Flick itself. Nothing leaves the computer, and an original is never written to.
"""
import ctypes, html, json, os, re, subprocess, tempfile, zipfile
import xml.etree.ElementTree as xml
from html.parser import HTMLParser
from kit import Refused

PICTURES='jpg jpeg png bmp gif tif tiff webp heic heif jfif'.split()
name=lambda path:f'“{os.path.basename(path)}”'
ext=lambda path:os.path.splitext(path)[1][1:].lower()

def pdfium():
    try:
        import pypdfium2, pypdfium2.raw
        return pypdfium2
    except (ImportError,OSError):raise Refused('Flick is still getting the part that reads PDFs. Try again in a minute.')
def opened(path,password=None):
    lib=pdfium()
    try:doc=lib.PdfDocument(path,password=password)
    except lib.PdfiumError as problem:
        if 'assword' in str(problem):raise Refused(f'{name(path)} is locked with a password. Open it, then save a copy without one.')
        raise Refused(f'{name(path)} can’t be opened. It may be damaged.')
    doc.init_forms();return doc
def fresh(path):
    if os.path.lexists(path):raise Refused(f'{name(path)} is already there.')
    return path

# --- Pictures ---------------------------------------------------------------------------------------------------------

def flick(*args,timeout=40):
    """Flick's own exe, for what only Windows can do with a picture."""
    exe=os.environ.get('FLICK_EXE','')
    if not exe:raise Refused('Flick can’t read pictures here.')
    try:done=subprocess.run([exe,'--picture',*args],capture_output=True,timeout=timeout,creationflags=getattr(subprocess,'CREATE_NO_WINDOW',0))
    except (OSError,subprocess.TimeoutExpired):raise Refused('That picture took too long to read.')
    try:out=json.loads(done.stdout)
    except ValueError:raise Refused('That picture can’t be opened.')
    if out.get('error'):raise Refused(out['error'])
    return out
def written(lines):
    """Lines of a picture in reading order, with what stands side by side on one line."""
    rows=[]
    for one in sorted(lines,key=lambda l:l['box'][1]+l['box'][3]/2):
        middle=one['box'][1]+one['box'][3]/2
        if rows and abs(middle-rows[-1][0])<one['box'][3]*.6:rows[-1][1].append(one)
        else:rows.append((middle,[one]))
    return '\n'.join('   '.join(l['text'] for l in sorted(row,key=lambda l:l['box'][0])) for _,row in rows)
def bmp(path,bitmap):
    """A rendered page as a file Windows can read, without another library."""
    import struct
    size=bitmap.stride*bitmap.height;bits=bitmap.n_channels*8
    head=b'BM'+struct.pack('<IHHI',54+size,0,0,54)+struct.pack('<IiiHHIIiiII',40,bitmap.width,-bitmap.height,1,bits,0,size,0,0,0,0)
    with open(path,'wb') as f:f.write(head);f.write(bytes(bitmap.buffer))
def seen(page):
    """The words of a page that is only a picture of one."""
    with tempfile.TemporaryDirectory(prefix='flick-page-') as folder:
        shot=os.path.join(folder,'page.bmp');bitmap=page.render(scale=1700/max(200,page.get_width()));bmp(shot,bitmap);bitmap.close()
        return written(flick('words',shot)['lines'])

# --- Reading ----------------------------------------------------------------------------------------------------------

class Words(HTMLParser):
    BREAKS={'p','br','div','li','tr','h1','h2','h3','h4','h5','h6','table','section','article'}
    def __init__(self):super().__init__();self.out=[];self.quiet=0
    def handle_starttag(self,tag,_):
        if tag in ('script','style','head'):self.quiet+=1
        elif tag in self.BREAKS:self.out.append('\n')
        elif tag in ('td','th'):self.out.append('   ')
    def handle_endtag(self,tag):
        if tag in ('script','style','head'):self.quiet=max(0,self.quiet-1)
    def handle_data(self,data):
        if not self.quiet:self.out.append(data)
def paragraphs(root,para,run,tab,line,cell):
    """The words of a Word or OpenDocument file, one paragraph a line and a table row on one."""
    out=[]
    def inside(node):
        text=''
        for part in node.iter():
            if part.tag in run and part.text:text+=part.text
            elif part.tag in tab:text+='\t'
            elif part.tag in line:text+='\n'
        return text
    def walk(node):
        for child in node:
            if child.tag==cell[0]:out.append('   '.join(' '.join(inside(c).split()) for c in child if c.tag==cell[1]))
            elif child.tag in para:out.append(inside(child))
            else:walk(child)
    walk(root);return '\n'.join(out)
def word(path):
    w='{http://schemas.openxmlformats.org/wordprocessingml/2006/main}'
    with zipfile.ZipFile(path) as z:root=xml.fromstring(z.read('word/document.xml'))
    return paragraphs(root,{w+'p'},{w+'t'},{w+'tab'},{w+'br',w+'cr'},(w+'tr',w+'tc'))
def odt(path):
    t='{urn:oasis:names:tc:opendocument:xmlns:text:1.0}';b='{urn:oasis:names:tc:opendocument:xmlns:table:1.0}'
    with zipfile.ZipFile(path) as z:root=xml.fromstring(z.read('content.xml'))
    out=[]
    def walk(node):
        for child in node:
            if child.tag==b+'table-row':out.append('   '.join(' '.join(''.join(c.itertext()).split()) for c in child if c.tag==b+'table-cell'))
            elif child.tag in (t+'p',t+'h'):out.append(''.join(child.itertext()))
            else:walk(child)
    walk(root);return '\n'.join(out)
SKIPPED={'fonttbl','colortbl','stylesheet','info','pict','object','header','footer','generator','themedata','listtable','listoverridetable','rsidtbl','datastore','latentstyles','xmlnstbl'}
def rtf(path):
    with open(path,'rb') as f:raw=f.read(20_000_000).decode('latin-1')
    page=re.search(r'\\ansicpg(\d+)',raw);code='cp'+(page[1] if page else '1252');out=[];stack=[];skip=False;after=1;left=0;held=bytearray()
    def flush():
        if held:
            try:out.append(held.decode(code,'replace'))
            except LookupError:out.append(held.decode('cp1252','replace'))
            held.clear()
    for m in re.finditer(r"\\([a-z]{1,32})(-?\d+)? ?|\\'([0-9a-fA-F]{2})|\\([^a-z])|([{}])|([^\\{}\r\n]+)",raw):
        command,number,byte,sign,brace,text=m.groups()
        if byte:
            if left:left-=1
            elif not skip:held.append(int(byte,16))
            continue
        flush()
        if brace=='{':stack.append((skip,after))
        elif brace=='}':skip,after=stack.pop() if stack else (False,1)
        elif sign=='*':skip=True
        elif skip and command!='u':continue
        elif sign in ('\\','{','}'):out.append(sign)
        elif sign=='~':out.append('\u00a0')
        elif command in SKIPPED:skip=True
        elif command in ('par','line','row','page','sect'):out.append('\n')
        elif command in ('tab','cell'):out.append('\t')
        elif command=='uc':after=int(number or 1)
        elif command=='u' and not skip:out.append(chr(int(number)%65536));left=after
        elif command in ('emdash','endash','lquote','rquote','ldblquote','rdblquote','bullet'):out.append(dict(emdash='—',endash='–',lquote='‘',rquote='’',ldblquote='“',rdblquote='”',bullet='•')[command])
        elif text:
            if left:text,left=text[left:],max(0,left-len(text))
            out.append(text)
    flush();return ''.join(out).encode('utf-16','surrogatepass').decode('utf-16','replace')
def plain(path):
    with open(path,'rb') as f:raw=f.read(5_000_000)
    for code in ('utf-8-sig','utf-16' if raw[:2] in (b'\xff\xfe',b'\xfe\xff') else 'utf-8','cp1252','latin-1'):
        try:return raw.decode(code)
        except UnicodeDecodeError:pass
def page_html(path):
    found=re.search(rb'charset=["\']?([\w-]+)',open(path,'rb').read(4096));words=Words()
    try:text=open(path,encoding=found[1].decode() if found else 'utf-8',errors='replace').read(5_000_000)
    except LookupError:text=plain(path)
    words.feed(text);return re.sub(r'\n\s*\n+','\n\n',html.unescape(''.join(words.out))).strip()
TEXTS=dict(docx=word,odt=odt,rtf=rtf,txt=plain,md=plain,csv=plain,html=page_html,htm=page_html)
def read_one(path,pages,scan):
    kind=ext(path)
    if kind=='pdf':
        doc=opened(path)
        try:
            text=[];scanned=0
            for i in range(min(pages,len(doc))):
                page=doc[i];words=page.get_textpage().get_text_bounded().replace('\r\n','\n')
                if scan and len(words.strip())<12:
                    try:words=seen(page);scanned+=1
                    except Refused:pass
                text.append(f'[page {i+1}]\n{words}' if len(doc)>1 else words)
            return dict(text='\n'.join(text),pages=len(doc),scanned=scanned,fields=fields(doc))
        finally:doc.close()
    if kind in PICTURES:return dict(text=written(flick('words',path)['lines']) if scan else '',pages=1,scanned=int(scan))
    if kind in TEXTS:
        try:return dict(text=TEXTS[kind](path),pages=1,scanned=0)
        except (KeyError,ValueError,zipfile.BadZipFile,xml.ParseError):raise Refused(f'{name(path)} can’t be opened. It may be damaged.')
    if kind=='doc':raise Refused(f'{name(path)} is an old kind of Word file. Open it in Word to read it, or save it as .docx.')
    raise Refused(f'Flick can’t read this kind of file: {name(path)}.')

# --- Forms ------------------------------------------------------------------------------------------------------------

def told(call,*args):
    """One of PDFium's texts: asked for its length, then for itself."""
    size=call(*args,None,0)
    if size<=2:return ''
    raw=ctypes.create_string_buffer(size);call(*args,ctypes.cast(raw,ctypes.POINTER(ctypes.c_ushort)),size)
    return raw.raw[:size-2].decode('utf-16-le','replace')
def widgets(doc):
    """Every box of the form as (page, annotation, name, kind, bounds), still open."""
    r=pdfium().raw;form=doc.formenv
    if not form:return
    for n in range(len(doc)):
        page=doc[n]
        for i in range(r.FPDFPage_GetAnnotCount(page)):
            a=r.FPDFPage_GetAnnot(page,i)
            if not a:continue
            try:
                if r.FPDFAnnot_GetSubtype(a)!=r.FPDF_ANNOT_WIDGET:continue
                box=r.FS_RECTF();r.FPDFAnnot_GetRect(a,box)
                yield n,page,a,told(r.FPDFAnnot_GetFormFieldName,form,a),r.FPDFAnnot_GetFormFieldType(form,a),(min(box.left,box.right),min(box.top,box.bottom),max(box.left,box.right),max(box.top,box.bottom))
            finally:r.FPDFPage_CloseAnnot(a)
def label(page,box,tick):
    """The words printed closest to a box: to its left on the same line, otherwise just above it. A tick box reads from its right."""
    l,b,r,t=box;words=page.get_textpage()
    get=lambda *at:' '.join(words.get_text_bounded(*at).split())
    right=get(r+1,b-1,r+261,t+1);left=get(max(0,l-230),b,max(1,l-1),max(b+8,t-2));above=get(l-2,t+1,max(r,l+138),t+14)
    return next((x for x in ([right,left,above] if tick else [left,above,right]) if x),'')[-120:]
def fields(doc):
    r=pdfium().raw;form=doc.formenv;out=[];known={}
    for n,page,a,title,kind,box in widgets(doc):
        if kind in (r.FPDF_FORMFIELD_PUSHBUTTON,r.FPDF_FORMFIELD_UNKNOWN):continue
        title=title or f'field {len(out)+1}';flags=r.FPDFAnnot_GetFormFieldFlags(form,a)
        value=told(r.FPDFAnnot_GetFormFieldValue,form,a);options=[]
        if kind==r.FPDF_FORMFIELD_RADIOBUTTON:
            option=told(r.FPDFAnnot_GetFormFieldExportValue,form,a);on=bool(r.FPDFAnnot_IsChecked(form,a))
            if title in known:
                known[title]['options'].append(option)
                if on:known[title]['value']=option
                continue
            what,value,options='choice',option if on else '',[option]
        elif title in known:continue
        elif kind==r.FPDF_FORMFIELD_CHECKBOX:what,value='tick','yes' if r.FPDFAnnot_IsChecked(form,a) else 'no'
        elif kind in (r.FPDF_FORMFIELD_COMBOBOX,r.FPDF_FORMFIELD_LISTBOX):
            what='list';options=[told(r.FPDFAnnot_GetOptionLabel,form,a,i) for i in range(max(0,r.FPDFAnnot_GetOptionCount(form,a)))]
        elif kind==r.FPDF_FORMFIELD_SIGNATURE:what='signature'
        else:what='long text' if flags&1<<12 else 'text'
        row=known[title]=dict(name=title,label=label(page,box,what=='tick'),kind=what,value=value,page=n+1);out.append(row)
        if options:row['options']=options
        limit=ctypes.c_float()
        if kind==r.FPDF_FORMFIELD_TEXTFIELD and r.FPDFAnnot_GetNumberValue(a,b'MaxLen',limit) and limit.value>0:row['limit']=int(limit.value)
        if flags&1:row['locked']=True
    return out
def wide(text):
    raw=(text+'\0').encode('utf-16-le');return ctypes.cast(ctypes.create_string_buffer(raw,len(raw)),ctypes.POINTER(ctypes.c_ushort))
def answer(doc,values):
    """Put answers in the way a person at a screen does, so the form draws them itself."""
    r=pdfium().raw;form=doc.formenv
    for n,page,a,title,kind,box in widgets(doc):
        if title not in values or r.FPDFAnnot_GetFormFieldFlags(form,a)&1 or kind==r.FPDF_FORMFIELD_SIGNATURE:continue
        value=values[title];x,y=(box[0]+box[2])/2,(box[1]+box[3])/2
        def press():r.FORM_OnLButtonDown(form,page,0,x,y);r.FORM_OnLButtonUp(form,page,0,x,y)
        if kind==r.FPDF_FORMFIELD_CHECKBOX:
            if bool(r.FPDFAnnot_IsChecked(form,a))!=(value.casefold() in ('yes','true','1','on','x')):press()
        elif kind==r.FPDF_FORMFIELD_RADIOBUTTON:
            if told(r.FPDFAnnot_GetFormFieldExportValue,form,a).casefold()==value.casefold() and not r.FPDFAnnot_IsChecked(form,a):press()
        else:
            if not r.FORM_SetFocusedAnnot(form,a):press()
            options=[told(r.FPDFAnnot_GetOptionLabel,form,a,i) for i in range(max(0,r.FPDFAnnot_GetOptionCount(form,a)))] if kind!=r.FPDF_FORMFIELD_TEXTFIELD else []
            if value in options:r.FORM_SetIndexSelected(form,page,options.index(value),True)
            else:r.FORM_SelectAllText(form,page);r.FORM_ReplaceSelection(form,page,wide(value.replace('\r\n','\n').replace('\n','\r')))
        r.FORM_ForceToKillFocus(form)
INK=(13,26,102,255)
def font(doc,text):
    """A font that has these letters. The one every PDF reader has covers Western ones."""
    r=pdfium().raw
    try:text.encode('cp1252');return r.FPDFText_LoadStandardFont(doc,b'Helvetica')
    except UnicodeEncodeError:pass
    path=os.path.join(os.environ.get('SystemRoot',r'C:\Windows'),'Fonts','arial.ttf')
    try:
        with open(path,'rb') as f:raw=f.read()
    except OSError:raise Refused('Flick has no letters for that writing on this PC.')
    return r.FPDFText_LoadFont(doc,(ctypes.c_uint8*len(raw)).from_buffer_copy(raw),len(raw),r.FPDF_FONT_TRUETYPE,True)
def write_on(doc,page,face,text,x,y,size,ink=(0,0,0,255)):
    r=pdfium().raw;one=r.FPDFPageObj_CreateTextObj(doc,face,size)
    if not one or not r.FPDFText_SetText(one,wide(text)):raise Refused('The words couldn’t be written on that page.')
    r.FPDFPageObj_SetFillColor(one,*ink);r.FPDFPageObj_Transform(one,1,0,0,1,x,y);r.FPDFPage_InsertObject(page,one)
def fill(q):
    doc=opened(q['path'])
    try:
        to=fresh(q['to']);answer(doc,q.get('values') or {})
        for n in {m['page'] for m in q.get('marks') or []}:
            page=doc[n-1]
            for m in [m for m in q['marks'] if m['page']==n]:write_on(doc,page,font(doc,m['text']),m['text'],m['x'],m['y'],m['size'],INK)
            if not pdfium().raw.FPDFPage_GenerateContent(page):raise Refused('The words couldn’t be written on that page.')
        doc.save(to)
    finally:doc.close()
    # Read back from the disk, never from memory.
    check=opened(to)
    try:return dict(fields=fields(check))
    finally:check.close()
def spots(q):
    """Where to write beside a printed label on a page without fields."""
    doc=opened(q['path']);out={x:[] for x in q['labels']}
    try:
        for n in range(len(doc)):
            page=doc[n];words=page.get_textpage();_,_,edge,_=page.get_cropbox()
            for text in q['labels']:
                look=words.search(text,match_case=False)
                while hit:=look.get_next():
                    boxes=[words.get_charbox(i,loose=True) for i in range(hit[0],hit[0]+hit[1])];boxes=[b for b in boxes if b[2]>b[0]]
                    if not boxes:continue
                    r=max(b[2] for b in boxes);b0=min(b[1] for b in boxes);t=max(b[3] for b in boxes);high=max(8,t-b0)
                    after=words.get_text_bounded(r+.5,b0,edge,max(t,b0+6)).split('\r\n')[0];rest=after.strip(' :\t\r\n')
                    # Only onto a blank: nothing after the label, or a ruled gap made of dots or lines.
                    gap=len(rest)-len(rest.lstrip('_.…·-'))
                    if rest and gap<3:continue
                    x=r+6
                    if gap>=3:
                        i=hit[0]+hit[1]
                        while i<words.count_chars() and words.get_text_range(i,1) in ' :\t':i+=1
                        if i<words.count_chars():x=max(x,words.get_charbox(i)[0]+3)
                    out[text].append(dict(page=n+1,x=x,y=b0+high*.24,size=min(14,max(9,high*.94)),room=edge-x-18))
        return dict(spots=out)
    finally:doc.close()

# --- Making PDFs ------------------------------------------------------------------------------------------------------

def typed(text):
    """Plain writing on sheets of A4."""
    doc=pdfium().PdfDocument.new();r=pdfium().raw;face=font(doc,text);size,step,edge,(w,h)=11,15,56,(595,842)
    def long(line):
        one=r.FPDFPageObj_CreateTextObj(doc,face,size);r.FPDFText_SetText(one,wide(line));n=[ctypes.c_float() for _ in range(4)]
        r.FPDFPageObj_GetBounds(one,*n);r.FPDFPageObj_Destroy(one);return n[2].value-n[0].value
    lines=[]
    for part in text.replace('\t','    ').replace('\r\n','\n').split('\n'):
        now=''
        for piece in re.findall(r'\s*\S+',part.rstrip()):
            while len(piece)>1 and long(piece.strip())>w-edge*2:
                cut=max(1,int(len(piece)*(w-edge*2)/long(piece)))-1 or 1;lines+=[now] if now else [];lines.append(piece[:cut].strip());now='';piece=piece[cut:]
            if now and long(now+piece)>w-edge*2:lines.append(now);now=piece.strip()
            else:now+=piece
        lines.append(now)
    per=int((h-edge*2)/step)
    for start in range(0,max(1,len(lines)),per):
        page=doc.new_page(w,h)
        for i,line in enumerate(lines[start:start+per]):
            if line.strip():write_on(doc,page,face,line,edge,h-edge-size-i*step,size)
        r.FPDFPage_GenerateContent(page)
    return doc
def pictured(path):
    """On a sheet of paper, the way round the picture is."""
    lib=pdfium();doc=lib.PdfDocument.new()
    with tempfile.TemporaryDirectory(prefix='flick-pic-') as folder:
        jpeg=os.path.join(folder,'a.jpg');flick('jpeg',path,jpeg)
        image=lib.PdfImage.new(doc)
        with open(jpeg,'rb') as f:data=f.read()
    import io;image.load_jpeg(io.BytesIO(data),inline=True);iw,ih=image.get_px_size();w,h=(842,595) if iw>ih else (595,842)
    page=doc.new_page(w,h);scale=min((w-36)/iw,(h-36)/ih);iw*=scale;ih*=scale
    image.set_matrix(lib.PdfMatrix().scale(iw,ih).translate((w-iw)/2,(h-ih)/2));page.insert_obj(image);page.gen_content();return doc
def document(path):
    kind=ext(path)
    if kind=='pdf':return opened(path)
    if kind in PICTURES:return pictured(path)
    if kind in ('txt','md','csv'):return typed(plain(path))
    raise Refused(f'{name(path)} can’t be turned into a PDF here. Open it in its app and choose Save as PDF.')
def join(q):
    to=fresh(q['to']);out=pdfium().PdfDocument.new();counts=[]
    for path in q['paths']:
        doc=document(path);counts.append(len(doc));out.import_pages(doc);doc.close()
    if q.get('keep'):
        for i in reversed(range(len(out))):
            if i+1 not in q['keep']:out.del_page(i)
    if not len(out):raise Refused('That would leave no pages.')
    out.save(to);out.close();check=opened(to);pages=len(check);check.close()
    return dict(pages=pages,counts=counts)

def ask(job,**q):
    if job=='read':
        out=[]
        for path in q['paths']:
            try:out.append(read_one(path,q.get('pages',40),q.get('scan',True)))
            except Refused as no:out.append(dict(error=str(no)))
        return dict(files=out)
    return dict(fill=fill,spots=spots,join=join)[job](q)
