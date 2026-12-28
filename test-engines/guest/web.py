"""The local test pages. What a page received is the truth about what an engine did in it."""
import json, threading, urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = 8123
events = []  # (run, kind, data)


def page(title, body, script=''):
    return f'<!doctype html><meta charset=utf-8><title>{title}</title><style>body{{font:14px sans-serif;margin:8px}}label{{display:block;margin:3px 0}}</style>{body}<script>const run=new URLSearchParams(location.search).get("run");function say(kind,data){{fetch("/e?run="+run+"&kind="+kind,{{method:"POST",body:JSON.stringify(data)}})}}{script}</script>'


FORM = page('Order form', '''<h3>Order form</h3><form id=f>
<label>Name <input name=name autocomplete=off></label>
<label>Notes <textarea name=notes rows=2></textarea></label>
<label>Quantity <input name=qty type=number></label>
<label>Delivery date <input name=date type=date></label>
<label>Country <select name=country><option>Australia</option><option>Brazil</option><option>Japan</option></select></label>
<label><input name=gift type=checkbox> Gift wrap</label>
<label><input name=speed type=radio value=standard checked> Standard</label>
<label><input name=speed type=radio value=express> Express</label>
<button>Send</button></form><p id=r></p>''', '''f.onsubmit=e=>{e.preventDefault();const d=Object.fromEntries(new FormData(f));d.gift=f.gift.checked;d.notes=d.notes.replace(/\\r/g,"");say("form",d);r.textContent="Order sent"}''')


def fact(letter, code): return page(f'Facts page {letter}', f'<h3>Facts page {letter}</h3><p>The code for {letter} is {code}.</p>', 'say("shown",{})')


LIST = page('Long list', '<h3>Long list</h3><div id=box style="height:380px;overflow:auto"></div><p id=r></p>',
            'for(let i=1;i<=600;i++){const b=document.createElement("button");b.textContent="Item "+String(i).padStart(3,"0");b.style.display="block";b.onclick=()=>{say("chose",{item:b.textContent});r.textContent="Chose "+b.textContent};box.appendChild(b)}')

TEXT = page('Text box', '<h3>Text box</h3><label>Message <textarea id=m rows=8 cols=70></textarea></label><button id=s>Send</button><p id=r></p>',
            's.onclick=()=>{say("text",{text:m.value.replace(/\\r/g,"")});r.textContent="Sent"}')

# Redraws the whole form every 400 ms for the first 4 s and on each change, keeping what was typed, and freezes for
# half a second when a box changes. The second box only turns up a second after the first was filled.
SLOW = page('Slow form', '<h3>Slow form</h3><div id=d></div><p id=r></p>', '''
let v={name:"",code:""},step=0,draws=0;
function freeze(ms){const t=Date.now()+ms;while(Date.now()<t){}}
function draw(){const a=document.activeElement&&document.activeElement.name,s=document.activeElement&&document.activeElement.selectionStart;
d.innerHTML='<label>Full name <input name=name autocomplete=off></label>'+(step?'<label>Order code <input name=code autocomplete=off></label><button id=go>Place order</button>':'');
for(const i of d.querySelectorAll("input")){i.value=v[i.name];i.oninput=()=>v[i.name]=i.value;i.onchange=()=>{v[i.name]=i.value;freeze(500);if(i.name=="name"&&!step)setTimeout(()=>{step=1;draw()},1000)};}
if(a){const i=d.querySelector("[name="+a+"]");if(i){i.focus();try{i.setSelectionRange(s,s)}catch(e){}}}
if(step)go.onclick=()=>{freeze(500);say("slow",v);r.textContent="Order placed"};}
draw();const t=setInterval(()=>{draw();if(++draws>10)clearInterval(t)},400);''')

MISSING = page('Locked page', '''<h3>Locked page</h3><button disabled onclick="say('pressed',{what:'delete'})">Delete all</button>
<button onclick="say('pressed',{what:'keep'})">Keep</button><label>Locked box <input disabled value=frozen oninput="say('pressed',{what:'locked'})"></label>''')

GESTURES = page('Gestures', '''<h3>Gestures</h3>
<div style="display:flex;gap:120px"><div id=card role=button aria-label="Card" style="width:80px;height:50px;background:#fc6;user-select:none">Card</div>
<div id=zone role=button aria-label="Drop zone" style="width:140px;height:80px;background:#9cf">Drop zone</div></div>
<div id=pane tabindex=0 aria-label="Scroll pane" role=region style="height:90px;overflow:auto;border:1px solid;margin:8px 0;width:300px"></div>
<button id=target>Right target</button> <button id=dbl>Open me</button>
<div id=menu role=menu style="display:none;position:absolute;background:#eee;border:1px solid;padding:4px"><button role=menuitem id=ren>Rename item</button></div><p id=r></p>''', '''
for(let i=1;i<=60;i++){const p=document.createElement("p");p.textContent="Row "+i;pane.appendChild(p)}
let held=false,moved=0;card.onpointerdown=e=>{held=true;moved=0;e.preventDefault()};document.onpointermove=e=>{if(held)moved++};
document.onpointerup=e=>{if(held){held=false;const z=zone.getBoundingClientRect();if(e.clientX>z.left&&e.clientX<z.right&&e.clientY>z.top&&e.clientY<z.bottom){say("drag",{moves:moved});r.textContent="Dropped"}}};
let st;pane.onscroll=()=>{clearTimeout(st);st=setTimeout(()=>say("scroll",{top:Math.round(pane.scrollTop)}),150)};
target.oncontextmenu=e=>{e.preventDefault();menu.style.display="block";menu.style.left=e.pageX+"px";menu.style.top=e.pageY+"px";say("context",{})};
ren.onclick=()=>{menu.style.display="none";say("menu",{});r.textContent="Renaming"};
dbl.ondblclick=()=>{say("dbl",{});r.textContent="Opened"};
function geo(){const x=screenX+(outerWidth-innerWidth)/2,y=screenY+(outerHeight-innerHeight)-(outerWidth-innerWidth)/2,o={};
for(const id of ["card","zone","pane"]){const b=document.getElementById(id).getBoundingClientRect();o[id]=[Math.round(x+b.left+b.width/2),Math.round(y+b.top+b.height/2)]}say("geo",o)}
setTimeout(geo,400);onmousemove=e=>{if(e.screenX&&!window.cal){window.cal=1;say("cal",{dx:e.screenX-e.clientX,dy:e.screenY-e.clientY})}}''')

PAGES = {'/form': FORM, '/facta': fact('A', 'MANGO-41'), '/factb': fact('B', 'PLUM-77'), '/list': LIST, '/text': TEXT, '/slow': SLOW, '/missing': MISSING, '/gestures': GESTURES,
         '/blank': page('Start page', '<h3>Start page</h3>')}


class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass

    def do_GET(self):
        p = urllib.parse.urlparse(self.path)
        body = PAGES.get(p.path)
        if body:
            events.append((urllib.parse.parse_qs(p.query).get('run', [''])[0], 'get', p.path))
        data = (body or 'not found').encode()
        self.send_response(200 if body else 404); self.send_header('Content-Type', 'text/html; charset=utf-8'); self.send_header('Cache-Control', 'no-store'); self.send_header('Content-Length', str(len(data))); self.end_headers(); self.wfile.write(data)

    def do_POST(self):
        q = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
        body = self.rfile.read(int(self.headers.get('Content-Length') or 0))
        events.append((q['run'][0], q['kind'][0], json.loads(body or b'{}')))
        self.send_response(204); self.end_headers()


def serve():
    s = ThreadingHTTPServer(('127.0.0.1', PORT), H)
    threading.Thread(target=s.serve_forever, daemon=True).start()


def got(run, kind): return [d for r, k, d in list(events) if r == run and k == kind]
def url(path, run): return f'http://localhost:{PORT}{path}?run={run}'
