"""The provider for your own model server, against a make-believe one. Takes no mouse, keyboard or screen.
   python3 test/local_test.py AGENT SOCKET     (a built flick-agent with cu3 beside it)"""
import json, os, signal, subprocess, sys, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
agent, sock = sys.argv[1:3]; script, seen, cut = [], [], []; bad = 0
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_POST(self):
        body = json.loads(self.rfile.read(int(self.headers['Content-Length']))); seen.append((body, self.headers.get('Authorization')))
        step = script.pop(0) if script else 'nothing planned'
        if callable(step): step = step()
        if isinstance(step, int):
            self.send_response(step); self.send_header('Location', 'http://127.0.0.1:%d/v1/elsewhere' % port); self.end_headers(); return
        m = {'role': 'assistant', 'content': step} if isinstance(step, str) else {'role': 'assistant', 'content': None, 'tool_calls': [
            {'id': 'c%d' % i, 'type': 'function', 'function': {'name': n, 'arguments': a if isinstance(a, str) else json.dumps(a)}} for i, (n, a) in enumerate(step)]}
        d = json.dumps({'choices': [{'message': m}]}).encode()
        try: self.send_response(200); self.send_header('Content-Length', str(len(d))); self.end_headers(); self.wfile.write(d); self.wfile.flush()
        except OSError: cut.append(1)
server = ThreadingHTTPServer(('127.0.0.1', 0), H); server.daemon_threads = True; port = server.server_port
threading.Thread(target=server.serve_forever, daemon=True).start()
def check(ok, what, more=''):
    global bad; bad += not ok; print('  ok  ' if ok else '  FAIL', what, '' if ok else more, flush=True)
class Flick:
    def __init__(self, url=None):
        env = dict(PATH='/usr/bin:/bin', HOME=os.environ['HOME'], USER=os.environ['USER'], TMPDIR=os.environ['TMPDIR'], FLICK_CU_SOCK=sock, FLICK_LOCAL_URL=url or f'http://127.0.0.1:{port}/v1', FLICK_LOCAL_MODEL='make-believe')
        self.p = subprocess.Popen([agent], env=env, text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL); self.said = []
        threading.Thread(target=lambda: [self.said.append(json.loads(l)) for l in self.p.stdout], daemon=True).start()
        self.send(serverKey='secret-1')
    def send(self, **q): self.p.stdin.write(json.dumps(q) + '\n'); self.p.stdin.flush()
    def until(self, key, wait=20, n=1):
        end = time.time() + wait
        while time.time() < end:
            hit = [e for e in list(self.said) if key in e]
            if len(hit) >= n: return hit[n - 1]
            time.sleep(.02)
        return {}
    def ask(self, text, *steps, **more):
        script[:] = steps; self.said.clear(); seen.clear(); self.send(text=text, utterance=text, **more)
    def family(self): return [l.split(None, 2) for l in subprocess.run(['ps', '-axo', 'pid=,ppid=,args='], capture_output=True, text=True).stdout.splitlines() if f'flick-agent-{self.p.pid}' in l]
f = Flick()
f.ask('hello', '<think>hm</think>Hello there.'); d = f.until('done')
check(d.get('done') == 'Hello there.' and d['outcome'] == 'answer', 'a plain answer', d)
check(seen[0][1] == 'Bearer secret-1' and 'secret' not in str(f.family()), 'the key goes to the server and is in no argument list')
names = {t['function']['name'] for t in seen[0][0]['tools']}; check({'state', 'act', 'open', 'files', 'mark'} <= names, 'it has the same tools as Claude', names)
f.ask('which apps are open', [('apps', {})], 'Several.'); d = f.until('done')
check(d.get('done') == 'Several.' and d['outcome'] == 'verified', 'a tool, then the answer', d)
m = seen[-1][0]['messages']; check(any('Hello there.' == x.get('content') for x in m) and m[-1]['role'] == 'tool' and len(m[-1]['content']) > 20, 'it still knows the chat and gets what the tool said')
f.ask('look at Finder', [('state', {'app': 'Finder'})], 'I was not allowed.', askApps=True); q = f.until('accessID'); f.send(accessID=q.get('accessID'), allow=False); d = f.until('done')
check('Finder' in q.get('accessMessage', '') and 'did not let you' in seen[-1][0]['messages'][-1]['content'], 'a step you refuse is not done, and it is told', q)
f.ask('only look', [('act', {'app': 'Finder', 'steps': [{'key': 'left'}]})], 'Explained.', review=True); f.until('done')
check('only to look' in seen[-1][0]['messages'][-1]['content'], '“only look” lets nothing be pressed')
f.ask('just read this page', [('act', {'app': 'Finder', 'steps': [{'key': 'left'}]})], 'Explained.', review=True); f.until('done')
check('only to look' in seen[-1][0]['messages'][-1]['content'], '“just read” also blocks actions')
f.ask('broken', [('state', '{"app": ')], 'Sorry.'); f.until('done'); check('not valid JSON' in seen[-1][0]['messages'][-1]['content'], 'arguments that make no sense do nothing')
f.ask('make the folder', [('files', {'do': 'folder', 'path': 'Documents/Flick test', 'last': True})]); d = f.until('done'); time.sleep(.4)
check(d.get('done') == 'Done.' and len(seen) == 1, 'a last step that shows it worked ends it at once', (d, len(seen)))
def slow(answer, t=1.5): return lambda: (time.sleep(t), answer)[1]
f.ask('first', slow([('apps', {})]), 'Both.'); time.sleep(.5); f.send(text='and this too', steer=True); f.until('done'); time.sleep(1)
check(len([e for e in f.said if 'done' in e]) == 1 and len(seen) == 2 and 'and this too' in str(seen[-1][0]['messages'][-1]), 'words added on the way join the same task', (len(seen), [e for e in f.said if 'done' in e]))
f.ask('go elsewhere', 307); d = f.until('done'); check(d.get('failed') and len(seen) == 1, 'it is never sent on to another address', d)
f.ask('no key', 401); d = f.until('done'); check('key' in d.get('done', ''), 'a refused key is said in words', d)
f.ask('long', slow([('files', {'do': 'folder', 'path': 'Documents/Flick test/never'})], 3)); time.sleep(.8); kin = f.family()
os.killpg(f.p.pid, signal.SIGTERM); time.sleep(1); left = f.family(); time.sleep(2.5)
check(len(kin) >= 2 and not left, 'Stop ends every part of it at once', (kin, left)); check(not os.path.exists(os.path.expanduser('~/Documents/Flick test/never')), 'and nothing is done afterwards')
f = Flick('http://127.0.0.1:9/v1'); f.ask('hello'); d = f.until('done'); check('No model server' in d.get('done', ''), 'no server is said in words', d); f.p.kill()
f = Flick('http://example.com/v1'); f.ask('hello'); d = f.until('done'); check('https' in d.get('done', ''), 'without https only this Mac is used', d); f.p.kill()
print('Local passed' if not bad else f'{bad} failed'); os._exit(bool(bad))
