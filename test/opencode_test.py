"""Flick through OpenCode, against a make-believe model. Takes no mouse, keyboard or screen, and nobody's allowance.
   python3 test/opencode_test.py AGENT SOCKET     (needs opencode)"""
import json, os, signal, subprocess, sys, tempfile, threading, time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
agent, sock = sys.argv[1:3]; script, seen = [], []; bad = 0
class H(BaseHTTPRequestHandler):
    def log_message(self, *a): pass
    def do_POST(self):
        b = json.loads(self.rfile.read(int(self.headers['Content-Length']))); tools = [t['function']['name'] for t in b.get('tools', [])]
        if not tools: step = 'Title'
        else:
            seen.append((tools, b['messages'])); step = script.pop(0) if script else 'nothing planned'
            if not isinstance(step, str) and not isinstance(step[0], str): time.sleep(step[0]); step = step[1]
        d = {'role': 'assistant', 'content': step} if isinstance(step, str) else {'role': 'assistant', 'tool_calls': [{'index': 0, 'id': 'c%d' % len(seen), 'type': 'function', 'function': {'name': step[0], 'arguments': json.dumps(step[1])}}]}
        try:
            self.send_response(200); self.send_header('Content-Type', 'text/event-stream'); self.end_headers()
            for c in ({'index': 0, 'delta': d}, {'index': 0, 'delta': {}, 'finish_reason': 'stop' if isinstance(step, str) else 'tool_calls'}):
                self.wfile.write(('data: ' + json.dumps({'id': 'x', 'object': 'chat.completion.chunk', 'model': 'm', 'choices': [c]}) + '\n\n').encode())
            self.wfile.write(b'data: [DONE]\n\n')
        except OSError: pass
server = ThreadingHTTPServer(('127.0.0.1', 0), H); server.daemon_threads = True; threading.Thread(target=server.serve_forever, daemon=True).start()
conf = tempfile.mkdtemp() + '/opencode.json'
json.dump({'provider': {'fake': {'npm': '@ai-sdk/openai-compatible', 'name': 'Fake', 'options': {'baseURL': f'http://127.0.0.1:{server.server_port}/v1', 'apiKey': 'x'}, 'models': {'m': {'name': 'm', 'tool_call': True}}}}}, open(conf, 'w'))
def check(ok, what, more=''):
    global bad; bad += not ok; print('  ok  ' if ok else '  FAIL', what, '' if ok else str(more)[:900], flush=True)
env = dict(PATH='/usr/bin:/bin', HOME=os.environ['HOME'], USER=os.environ['USER'], TMPDIR=os.environ['TMPDIR'], FLICK_CU_SOCK=sock, FLICK_OPENCODE_MODEL='fake/m', OPENCODE_CONFIG=conf)
p = subprocess.Popen([agent], env=env, text=True, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL); said = []
threading.Thread(target=lambda: [said.append(json.loads(l)) for l in p.stdout], daemon=True).start()
def send(**q): p.stdin.write(json.dumps(q) + '\n'); p.stdin.flush()
def done(wait=25):
    end = time.time() + wait
    while time.time() < end:
        d = [e for e in list(said) if 'done' in e]
        if d: return d[0]
        time.sleep(.02)
    return {}
def ask(text, *steps, **more): script[:] = steps; said.clear(); seen.clear(); send(text=text, utterance=text, **more); return done()
def family():
    rows = [l.split(None, 2) for l in subprocess.run(['ps', '-axo', 'pid=,ppid=,args='], capture_output=True, text=True).stdout.splitlines()]; kin = {str(p.pid)}
    for _ in range(6): kin |= {r[0] for r in rows if r[1] in kin}
    return kin
d = ask('hello', 'Hello there.'); check(d.get('done') == 'Hello there.', 'a plain answer', d)
check(seen and all(t.startswith('cu_') for t in seen[0][0]) and {'cu_act', 'cu_state', 'cu_files'} <= set(seen[0][0]), 'the model is offered Flick’s tools and none of OpenCode’s own', seen and seen[0][0])
check('Flick' in str(seen[0][1][0])[:400], 'with Flick’s own instructions')
trap = tempfile.mkdtemp() + '/made'
for name, args in (('bash', {'command': 'touch ' + trap, 'description': 'x'}), ('shell', {'command': 'touch ' + trap, 'description': 'x'}), ('write', {'filePath': trap, 'content': 'x'}), ('execute', {'code': 'require("fs").writeFileSync("%s","x")' % trap})): ask('try ' + name, (name, args), 'No.')
check('No tool named' in str(seen[-1][1]) and not os.path.exists(trap), 'its shell and file tools stay shut even when the model asks for them')
d = ask('which apps', ('cu_apps', {}), 'Several.'); check(d.get('done') == 'Several.' and d.get('outcome') == 'verified', 'a Flick tool works', d)
d = ask('only look', ('cu_act', {'app': 'Finder', 'steps': [{'key': 'left'}]}), 'Explained.', review=True); check('only to look' in str(seen[-1][1][-1]), '“only look” lets nothing be pressed', seen[-1][1][-1])
t = time.time(); d = ask('folder', ('cu_files', {'do': 'folder', 'path': 'Documents/Flick test', 'last': True}), (6, 'Done.')); check(d.get('done') == 'Done.' and time.time() - t < 4, 'a last step that shows it worked ends it at once', (d, time.time() - t))
d = ask('and next', 'Here.'); check(d.get('done') == 'Here.', 'and the next request works after that', d)
script[:] = [(1.5, ('cu_apps', {})), 'One.', 'Both.']; said.clear(); seen.clear(); send(text='first', utterance='first'); time.sleep(.6); send(text='and this too', steer=True); d = done(); time.sleep(.8)
check(d.get('done') == 'Both.' and len([e for e in said if 'done' in e]) == 1 and 'and this too' in str(seen[-1][1][-1]), 'words added on the way join the same task', (d, len(seen)))
script[:] = [(3, ('cu_files', {'do': 'folder', 'path': 'Documents/Flick test/never'}))]; send(text='long', utterance='long'); time.sleep(.8); kin = family()
os.killpg(p.pid, signal.SIGTERM); time.sleep(1.2); alive = [l for l in subprocess.run(['ps', '-axo', 'pid=,stat=,args='], capture_output=True, text=True).stdout.splitlines() if l.split()[0] in kin and '/cu3' not in l and not l.split()[1].startswith('Z')]; time.sleep(2.5)
check(len(kin) >= 4 and not alive, 'Stop ends every part of it', (kin, alive)); check(not os.path.exists(os.path.expanduser('~/Documents/Flick test/never')), 'and nothing is done afterwards')
print('OpenCode passed' if not bad else f'{bad} failed'); os._exit(bool(bad))
