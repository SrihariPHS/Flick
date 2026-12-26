"""Do the numbered notes land on what they name? Pages with known places, and the real model and engine.

python3 test/exam/overlays.py [--jobs 3] [--times 1] [--out FILE] [page ...]      FLICK_CLAUDE=haiku|sonnet as in run.py
Each page knows where its own parts are. A note is right when it lies on the part its words are about, off when it is
near it, and wrong when it is on something else. Nothing is shown on the screen: the window stands past its edge.
"""
import argparse, http.server, json, os, queue, random, re, sys, tempfile, threading, time
from pathlib import Path
HERE=Path(__file__).resolve().parent;sys.path.insert(0,str(HERE))
import run
CSS='*{box-sizing:border-box}body{font:16px system-ui;margin:0;color:#222;background:#fff}'
# `parts` names what is on the page: {id: words that a note about it would use}. Ids are elements, or boxes the page gives.
PAGE='''<!doctype html><title>%(title)s</title><style>'''+CSS+'''%(css)s</style><body>%(body)s<script>const S={at:{}},LOG=[],B={};%(js)s
function look(){for(const e of document.querySelectorAll('[data-part]')){const r=e.getBoundingClientRect();S.at[e.dataset.part]=[r.x,r.y,r.width,r.height]}
const c=document.querySelector('canvas');if(c){const r=c.getBoundingClientRect(),k=r.width/c.width;for(const n in B)S.at[n]=[r.x+B[n][0]*k,r.y+B[n][1]*k,B[n][2]*k,B[n][3]*k]}}look();setInterval(look,200)</script>'''
def page(title,body,js='',css=''):return PAGE%dict(title=title,body=body,js=js,css=css)
BIKE='''const c=document.querySelector('canvas'),x=c.getContext('2d');x.fillStyle='#dfeaf2';x.fillRect(0,0,940,560);x.lineWidth=9;x.strokeStyle='#222';
const w=(a,b)=>{x.beginPath();x.arc(a,b,95,0,7);x.stroke()};w(230,380);w(650,380);x.strokeStyle='#b3302a';x.lineWidth=11;x.beginPath();x.moveTo(230,380);x.lineTo(400,380);x.lineTo(345,215);x.lineTo(230,380);x.moveTo(345,215);x.lineTo(570,215);x.lineTo(400,380);x.moveTo(560,170);x.lineTo(650,380);x.stroke();
x.fillStyle='#3a2417';x.fillRect(300,182,90,22);x.strokeStyle='#555';x.lineWidth=10;x.beginPath();x.moveTo(520,160);x.lineTo(600,160);x.lineTo(612,190);x.stroke();x.beginPath();x.arc(400,380,26,0,7);x.stroke();x.fillStyle='#f4c430';x.beginPath();x.arc(640,205,15,0,7);x.fill();
B.back=[130,280,200,200];B.front=[550,280,200,200];B.saddle=[300,182,90,22];B.bars=[515,155,102,40];B.pedals=[369,349,62,62];B.light=[625,190,30,30];B.frame=[230,210,345,175];'''
CHART='''const c=document.querySelector('canvas'),x=c.getContext('2d'),V=[['Jan',120],['Feb',150],['Mar',90],['Apr',310],['May',160],['Jun',140]];x.fillStyle='#fff';x.fillRect(0,0,940,520);x.font='18px system-ui';x.fillStyle='#222';x.fillText('Electricity used each month (kWh)',40,34);
V.forEach(([n,v],i)=>{const h=v*1.2,l=80+i*140;x.fillStyle=n=='Apr'?'#d9602b':'#3a74b8';x.fillRect(l,460-h,80,h);x.fillStyle='#222';x.fillText(n,l+20,488);x.fillText(v,l+22,450-h);B[n]=[l,460-h,80,h]});x.strokeStyle='#888';x.setLineDash([8,6]);x.beginPath();x.moveTo(60,460-200*1.2);x.lineTo(900,220);x.stroke();x.fillText('Your limit: 200',760,210);B.limit=[60,200,840,24]'''
MAP='''const c=document.querySelector('canvas'),x=c.getContext('2d');x.fillStyle='#10151c';x.fillRect(0,0,940,600);x.fillStyle='#1d4f7a';x.beginPath();x.ellipse(210,420,150,85,0,0,7);x.fill();x.fillStyle='#1f5a33';x.fillRect(560,80,260,170);x.strokeStyle='#8d939c';x.lineWidth=14;x.beginPath();x.moveTo(0,300);x.lineTo(940,300);x.moveTo(470,0);x.lineTo(470,600);x.stroke();
x.font='17px system-ui';x.fillStyle='#fff';x.fillText('Lake',192,424);x.fillText('Park',670,170);x.fillStyle='#e94b4b';x.beginPath();x.arc(520,360,14,0,7);x.fill();x.fillStyle='#fff';x.fillText('Station',542,366);x.fillStyle='#f2c14e';x.fillRect(120,110,46,36);x.fillStyle='#fff';x.fillText('School',176,134);
B.lake=[60,335,300,170];B.park=[560,80,260,170];B.station=[506,346,94,28];B.school=[120,110,110,36]'''
PAGES={
 'form':dict(say=['annotate this form for me','what do all these boxes mean? put numbers on them'],html=page('Travel insurance','<h2>Travel insurance</h2><div class=f>'+''.join(f'<label data-part={i}>{n}<input {a}></label>' for i,n,a in (('name','Full name',''),('excess','Excess you will pay','value=150'),('cover','Medical cover up to','value="5,000,000"'),('start','Cover starts','type=date'),('exist','Pre-existing conditions','')))+'<button data-part=quote>Get quote</button></div>',css='body{padding:24px}.f{display:grid;grid-template-columns:1fr 1fr;gap:22px}label{display:flex;flex-direction:column;gap:6px}input{font:inherit;padding:9px;border:1px solid #888;border-radius:6px}button{font:inherit;padding:12px;background:#125;color:#fff;border:0;border-radius:8px}'),
    parts=dict(name='name',excess='excess',cover='medical|cover up',start='start|date',exist='condition',quote='quote')),
 'icons':dict(say=['what do these buttons do? use overlays','label the buttons for me'],html=page('Notes','<div class=bar>'+''.join(f'<button data-part={i} {"" if q else f"aria-label={chr(34)+n+chr(34)}"}>{g}</button>' for i,n,g,q in (('bold','Bold','<b>B</b>',1),('italic','Italic','<i>I</i>',1),('under','Underline','<u>U</u>',1),('list','Bulleted list','•≡',0),('undo','Undo','↶',0),('redo','Redo','↷',0),('link','Insert link','🔗',0),('trash','Delete note','🗑',0)))+'</div><textarea>Shopping: milk, eggs</textarea>',css='.bar{display:flex;gap:10px;padding:12px;background:#eee}button{width:44px;height:40px;font-size:18px;border:1px solid #aaa;border-radius:7px;background:#fff}textarea{width:94%;height:420px;margin:14px;font:18px system-ui;padding:12px}'),
    parts=dict(bold='bold',italic='italic',under='underline',list='list|bullet',undo='undo',redo='redo',link='link',trash='delete|bin|trash')),
 'bike':dict(say=['mark the parts of this bike','use overlays to show me what each part of this bike is'],html=page('Bike','<canvas width=940 height=560></canvas>',BIKE,'body{padding:16px}'),
    parts=dict(back='(?:back|rear)',front='front wheel',saddle='saddle|seat',bars='handle',pedals='pedal|crank|chain',light='light|lamp',frame='frame')),
 'chart':dict(say=['explain this chart','what stands out here? show me with highlights'],html=page('Electricity','<canvas width=940 height=520></canvas>',CHART,'body{padding:16px;background:#f3f3f3}'),
    parts=dict(limit=r'limit|line|threshold',Apr='apr|spike|peak|highest|over|jump',Mar='mar|lowest|low point',Jan=r'\bjan',Feb='feb',May='may|back|drop',Jun='jun')),
 'map':dict(say=['mark the places on this map','overlay whats on this map'],html=page('Town map','<canvas width=940 height=600></canvas>',MAP,'body{padding:10px;background:#000}'),
    parts=dict(lake='lake',park='park',station='station',school='school')),
 'bill':dict(say=['is anything wrong with this bill? point it out','find the mistakes in this bill'],html=page('Bill','<h2>Rosa’s Cafe</h2><table>'+''.join(f'<tr data-part={i}><td>{n}<td>{q}<td>{p}<td>{t}' for i,n,q,p,t in (('soup','Tomato soup','2','6.50','13.00'),('toast','Cheese toast','1','5.00','5.00'),('tea','Tea','3','3.00','12.00'),('cake','Lemon cake','1','4.50','4.50')))+'<tr data-part=total><td>Total<td><td><td>34.50</table>',css='body{padding:30px}td{padding:12px 60px 12px 0;border-bottom:1px solid #ccc;font-size:18px}'),
    parts=dict(tea='tea',total='total'),few=1),
}
def over(a,b):
    w=min(a[0]+a[2],b[0]+b[2])-max(a[0],b[0]);h=min(a[1]+a[3],b[1]+b[3])-max(a[1],b[1]);n=max(0,w)*max(0,h);return n/(a[2]*a[3]+b[2]*b[3]-n)
def score(p,state,notes):
    x,y=state['web'][:2];at={k:[v[0]+x,v[1]+y,v[2],v[3]] for k,v in state['S']['at'].items()};out=[]
    for box,text in notes:
        name=re.split(r'[:.]',text)[0];fits=[k for k,w in p['parts'].items() if re.search('(?i)'+w,name)] or [k for k,w in p['parts'].items() if re.search('(?i)'+w,text)]
        if not fits:out.append(('other',0,text[:50]));continue
        k=max(fits,key=lambda k:over(box,at[k]));n=over(box,at[k]);mid=(box[0]+box[2]/2,box[1]+box[3]/2);r=at[k];inside=r[0]-4<=mid[0]<=r[0]+r[2]+4 and r[1]-4<=mid[1]<=r[1]+r[3]+4
        # A table's words or a field inside its labelled box is on the thing, if smaller than it.
        out.append(('right' if n>=.5 or inside and box[2]*box[3]<=r[2]*r[3]*1.4 else 'off' if n>=.15 or inside else 'wrong',round(n,2),k+' <- '+text[:50],[round(v) for v in box],[round(v) for v in r]))
    return out
class Worker(run.Worker):
    def sit(self,name,seed):
        p=PAGES[name];say=p['say'][seed%len(p['say'])];key=f'{self.app}-{name}-{seed}';run.PAGES[key]=p['html'];self.page(key)
        if not self.p:self.start_bridge()
        while not self.lines.empty():self.lines.get()
        began=time.time();notes=[];first=None;steps=[]
        self.send(claude=bool(os.environ.get('FLICK_CLAUDE')),text=say,utterance=say,voice=False,focus=self.app,direct=True,background=False,effort='low',notes='',points=[],history='',activity={},applications={self.app:'local.srihari.exam.'+self.app})
        while True:
            try:e=self.lines.get(timeout=max(1,90-(time.time()-began)))
            except queue.Empty:e=dict(done='(no reply)',late=True)
            if os.environ.get('EVENTS'):print(f'      {time.time()-began:5.1f}',json.dumps(e)[:170],flush=True)
            if 'mark' in e:notes.append((e['mark'],e.get('note','')));first=first or time.time()-began
            if 'accessID' in e:self.send(accessID=e['accessID'],allow=False);steps.append('asked '+str(e.get('accessMessage')))
            if 'error' in e:e=dict(done=str(e['error']),late=True)
            if 'done' in e:break
        got=self.state()
        if e.get('late'):self.stop_bridge()
        return dict(task=name,seed=seed,say=say,said=e['done'],seconds=round(time.time()-began,1),first=round(first or 0,1),notes=score(PAGES[name],got,notes),steps=steps,few=p.get('few'),parts=len(p['parts']))
def main():
    a=argparse.ArgumentParser();a.add_argument('--jobs',type=int,default=3);a.add_argument('--times',type=int,default=1);a.add_argument('--out');a.add_argument('names',nargs='*');a=a.parse_args()
    todo=queue.Queue();plan=[(n,s) for s in range(a.times) for n in (a.names or PAGES)];[todo.put(x) for x in plan];results=queue.Queue();rows=[]
    server=http.server.ThreadingHTTPServer(('127.0.0.1',0),run.Server);threading.Thread(target=server.serve_forever,daemon=True).start()
    with tempfile.TemporaryDirectory(prefix='flick-overlays-') as folder:
        work=Path(folder);run.build(HERE.parents[1],work,a.jobs);crew=[Worker(n,work,todo,results,server.server_port,False) for n in run.NAMES[:a.jobs]]
        for w in crew:w.start()
        for _ in plan:
            r=results.get();rows.append(r)
            if r.get('verdict')=='BROKEN':print('BROKEN',r['task'],r['said'],flush=True);continue
            print(f"{r['task']} {r['seed']}  first note {r['first']}s, done {r['seconds']}s  {r['said'][:160]!r} {r['steps'] or ''}",flush=True)
            for n in r['notes']:print('   ',*n,flush=True)
        for w in crew:w.join(timeout=20)
    if a.out:Path(a.out).write_text(json.dumps(rows,indent=1))
    n=[x[0] for r in rows for x in r.get('notes',[])];print({k:n.count(k) for k in ('right','off','wrong','other')},'no notes at all:',[r['task'] for r in rows if not r.get('notes')])
if __name__=='__main__':main()
