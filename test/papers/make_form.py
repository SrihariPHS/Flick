"""Writes “Club form.pdf”, a form put together the way real ones are, with every kind of box. Run it again to change the form."""
import os
W,H=595,842
objs=[]
def add(body):objs.append(body);return len(objs)
def text(x,y,words,size=11):return f'BT /F0 {size} Tf {x} {y} Td ({words}) Tj ET\n'
catalog=add('');pages=add('');helv=add('<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>');dings=add('<< /Type /Font /Subtype /Type1 /BaseFont /ZapfDingbats >>')
page=add('');content=add('')
def stream(body,extra=''):return f'<< {extra} /Length {len(body)} >>\nstream\n{body}\nendstream'
fields=[];kids=[];ink=text(56,780,'Harbour Swimming Club: joining form',16)
def widget(title,kind,box,more='',label=None,at=None):
    global ink
    x,y,r,t=box
    n=add(f'<< /Type /Annot /Subtype /Widget /FT /{kind} /T ({title}) /Rect [{x} {y} {r} {t}] /F 4 /P {page} 0 R /DA (/Helv 11 Tf 0 g) {more} >>');fields.append(n);kids.append(n)
    if label:ink+=text(*(at or (56,y+5)),label)
    ink+=f'{x} {y} {r-x} {t-y} re S\n'
on=lambda s,size=14:add(stream(f'q BT /ZaDb {size} Tf 2 3 Td ({s}) Tj ET Q',f'/Type /XObject /Subtype /Form /BBox [0 0 {size} {size}] /Resources << /Font << /ZaDb {dings} 0 R >> >>'))
off=add(stream('','/Type /XObject /Subtype /Form /BBox [0 0 14 14]'))
widget('swimmer','Tx',(200,730,440,750),label='Name of swimmer')
widget('phone','Tx',(200,700,440,720),'/MaxLen 12',label='Contact phone')
widget('notes','Tx',(200,630,440,690),'/Ff 4096',label='Anything we should know',at=(56,675))
widget('squad','Ch',(200,600,340,620),'/Ff 131072 /Opt [(Minnows) (Dolphins) (Masters)]',label='Squad')
widget('days','Ch',(200,540,340,590),'/Opt [(Monday) (Wednesday) (Saturday)]',label='Best day',at=(56,575))
widget('photos','Btn',(56,510,70,524),f'/MK << /CA (4) >> /AS /Off /AP << /N << /Yes {on("4")} 0 R /Off {off} 0 R >> >>',label='Photos may be used in the newsletter',at=(78,513))
widget('declare','Btn',(56,480,70,494),f'/MK << /CA (4) >> /AS /Off /AP << /N << /Yes {on("4")} 0 R /Off {off} 0 R >> >>',label='I agree to the club rules',at=(78,483))
group=add('');fields.append(group);options=[]
ink+=text(56,453,'How will you pay?')
for x,value,words in ((200,'Card','Card'),(280,'Cash','Cash')):
    n=add(f'<< /Type /Annot /Subtype /Widget /Parent {group} 0 R /Rect [{x} 450 {x+14} 464] /F 4 /P {page} 0 R /MK << /CA (l) >> /AS /Off /AP << /N << /{value} {on("l")} 0 R /Off {off} 0 R >> >> >>');options.append(n);kids.append(n)
    ink+=text(x+20,453,words)+f'{x} 450 14 14 re S\n'
objs[group-1]=f'<< /FT /Btn /Ff 49152 /T (pay) /V /Off /Kids [{" ".join(f"{o} 0 R" for o in options)}] >>'
widget('number','Tx',(200,410,440,430),'/Ff 1 /V (HSC-2041)',label='Member number')
widget('signed','Sig',(200,360,440,390),label='Signature')
refs=lambda ns:' '.join(f'{n} 0 R' for n in ns)
objs[catalog-1]=f'<< /Type /Catalog /Pages {pages} 0 R /AcroForm << /Fields [{refs(fields)}] /DR << /Font << /Helv {helv} 0 R /ZaDb {dings} 0 R >> >> /DA (/Helv 0 Tf 0 g) /NeedAppearances true >> >>'
objs[pages-1]=f'<< /Type /Pages /Count 1 /Kids [{page} 0 R] >>'
objs[page-1]=f'<< /Type /Page /Parent {pages} 0 R /MediaBox [0 0 {W} {H}] /Contents {content} 0 R /Annots [{refs(kids)}] /Resources << /Font << /F0 {helv} 0 R >> >> >>'
objs[content-1]=stream(ink)
out=b'%PDF-1.7\n';at=[]
for n,body in enumerate(objs,1):at.append(len(out));out+=f'{n} 0 obj\n{body}\nendobj\n'.encode('latin-1')
start=len(out);out+=f'xref\n0 {len(objs)+1}\n0000000000 65535 f \n'.encode()+b''.join(f'{a:010} 00000 n \n'.encode() for a in at)+f'trailer\n<< /Size {len(objs)+1} /Root 1 0 R >>\nstartxref\n{start}\n%%EOF\n'.encode()
with open(os.path.join(os.path.dirname(os.path.abspath(__file__)),'Club form.pdf'),'wb') as f:f.write(out)
