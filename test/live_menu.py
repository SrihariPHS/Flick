"""Does a page hear what is chosen from its menus, with the menu shut and already open, and does a branch of its tree open?  python3 test/live_menu.py REPO BUILDS WORK [ENGINE] [front]
BUILDS holds Browser and cu3. In front only on a throwaway Mac. No model is used."""
import sys,os,http.server,threading,subprocess,time,json,re,shutil
FRONT=sys.argv[-1]=='front';sys.argv=[a for a in sys.argv if a!='front'];root,builds,work=sys.argv[1:4];sys.path[:0]=[root,root+'/test/exam'];import cu3
PAGE='''<title>T</title><h1>T</h1><div id=r></div><div id=t role=tree aria-label=Accounts></div><p id=log></p><script>
let U={who:'Only people I know',n:0};const O=['Only people I know','Everyone who writes','Nobody'];
function paint(){r.innerHTML='<label for=w>Who</label> <select id=w>'+O.map(o=>'<option'+(o==U.who?' selected':'')+'>'+o+'</option>').join('')+'</select> <button id=s>Save it</button><p>Saved: '+U.who+' '+U.n+'</p>';
['input','change'].forEach(n=>w.addEventListener(n,()=>{U.who=w.value;log.innerText+=n+' ';tell()}));s.onclick=()=>{U.n++;log.innerText+='click ';paint();tell()}}function tell(){fetch('/s',{method:'POST',body:JSON.stringify([U.who,U.n,log.innerText])})}paint();let X={};function tree(){t.innerHTML=[['Savings','Holiday pot'],['Cards','Blue card']].map(([g,k])=>`<button role=treeitem aria-level=1 aria-expanded=${!!X[g]} data-g="${g}"><span aria-hidden=true>${X[g]?'-':'+'}</span> ${g}</button>`+(X[g]?`<button role=treeitem aria-level=2 data-k="${k}">${k}</button>`:'')).join('');t.querySelectorAll('button').forEach(b=>b.onclick=()=>{if(b.dataset.g)X[b.dataset.g]=!X[b.dataset.g];log.innerText+='tree:'+(b.dataset.g||b.dataset.k)+' ';tree();tell()})}tree()</script>'''
GOT=[]
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):self.send_response(200);self.send_header('Content-Type','text/html');self.end_headers();self.wfile.write(PAGE.encode())
    def do_POST(self):GOT.append(json.loads(self.rfile.read(int(self.headers['Content-Length']))));self.send_response(200);self.end_headers()
    def log_message(self,*a):pass
sv=http.server.ThreadingHTTPServer(('127.0.0.1',0),H);threading.Thread(target=sv.serve_forever,daemon=True).start()
name='Quill';app=work+'/'+name+'.app';shutil.rmtree(app,ignore_errors=True);os.makedirs(app+'/Contents/MacOS');shutil.copy(builds+'/Browser',app+'/Contents/MacOS/'+name)
open(app+'/Contents/Info.plist','w').write(f'<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>local.srihari.exam.{name}</string><key>CFBundleName</key><string>{name}</string><key>CFBundleExecutable</key><string>{name}</string><key>CFBundlePackageType</key><string>APPL</string><key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict></dict></plist>')
subprocess.run(['open',*([] if FRONT else ['-g']),'-n','--env','EXAM_UNSEEN='+str(int(not FRONT)),'--env','EXAM_STATE='+work+'/st',app,'--args',f'http://127.0.0.1:{sv.server_port}/p/x']);time.sleep(2)
e=cu3.Engine(sys.argv[4] if len(sys.argv)>4 else builds+'/cu3');e.ready();lost=0
for i in range(12):
    want=['Everyone who writes','Nobody','Only people I know'][i%3]
    if i%2:cu3.perform(e,name,[dict(click='Who')],'^zzz',front=FRONT);time.sleep(1)
    t0=time.time();did=cu3.perform(e,name,[dict(set='Who',value=want),dict(click='Save it')],'^zzz',front=FRONT);ms=round(1000*(time.time()-t0));time.sleep(.4)
    ok=GOT and GOT[-1][0]==want;lost+=not ok;print('ok  ' if ok else 'LOST',want,ms,GOT[-1:] and GOT[-1][:2],GOT[-1:] and GOT[-1][2][-60:],did['why'])
for branch,leaf in (('Savings','Holiday pot'),('Cards','Blue card')):
    did=cu3.perform(e,name,[dict(click=branch),dict(click=leaf)],'^zzz',front=FRONT);time.sleep(.4)
    ok=GOT and f'tree:{branch} tree:{leaf}'.replace(' ','') in GOT[-1][2].replace(' ','');lost+=not ok;print('ok  ' if ok else 'LOST','tree',branch,leaf,GOT[-1:] and GOT[-1][2][-50:],did['why'])
print('lost',lost,'of 14');e.close();subprocess.run(['pkill','-f',app+'/']);sys.exit(bool(lost))
