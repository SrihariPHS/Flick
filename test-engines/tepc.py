"""A second, private test PC for the engine comparison: python3 tepc.py start|stop|shot FILE|key KEY...|text WORDS|click X Y|serve|run SCRIPT [secs]

It is its own copy of the Windows test disk in $TE_LAB (default "/Volumes/1tb Drive SSD/test-engines-lab"):
    mkdir -p $TE_LAB/vm $TE_LAB/share $TE_LAB/out
    cp -c <test lab>/vm/{disk.qcow2,vars.fd} $TE_LAB/vm/          # APFS clone, the original is not touched
No window on the Mac. The PC has no network at all except 10.0.2.100:80, which is `serve` on this Mac, so it cannot
send anything anywhere, and it cannot take another lab's errands (those go to 10.0.2.2, which is blocked)."""
import json, os, queue, socket, subprocess, sys, threading, time, http.server, urllib.request, urllib.parse

LAB = os.environ.get('TE_LAB', '/Volumes/1tb Drive SSD/test-engines-lab')
VM, MON, PORT = LAB + '/vm', '/tmp/test-engines.sock', 18990


def qmp(*calls):
    s = socket.socket(socket.AF_UNIX); s.connect(MON); f = s.makefile('rw'); f.readline(); out = []
    for c in (('qmp_capabilities', {}), *calls):
        f.write(json.dumps(dict(execute=c[0], arguments=c[1])) + '\n'); f.flush()
        while True:
            r = json.loads(f.readline())
            if 'return' in r or 'error' in r: out.append(r); break
    s.close(); return out[1:]


def start():
    subprocess.run(['qemu-system-aarch64', '-name', 'test-engines', '-M', 'virt,accel=hvf,highmem=on', '-cpu', 'host', '-smp', '4', '-m', '4096',
        '-drive', 'if=pflash,format=raw,readonly=on,file=/opt/homebrew/share/qemu/edk2-aarch64-code.fd', '-drive', 'if=pflash,format=raw,file=' + VM + '/vars.fd',
        '-device', 'ramfb', '-display', 'none', '-device', 'qemu-xhci,id=x', '-device', 'usb-kbd,bus=x.0', '-device', 'usb-tablet,bus=x.0',
        '-drive', 'if=none,id=d,format=qcow2,discard=unmap,file=' + VM + '/disk.qcow2', '-device', 'nvme,drive=d,serial=lab,bootindex=1',
        '-netdev', f'user,id=n,restrict=on,guestfwd=tcp:10.0.2.100:80-cmd:nc 127.0.0.1 {PORT}', '-device', 'virtio-net-pci,netdev=n',
        '-rtc', 'base=localtime', '-qmp', 'unix:' + MON + ',server=on,wait=off', '-daemonize', '-pidfile', VM + '/pid'], check=True)


def shot(path): qmp(('screendump', dict(filename=path, format='png')))


def keys(*names):
    for n in names: qmp(('send-key', dict(keys=[dict(type='qcode', data=k) for k in n.split('+')]))); time.sleep(.06)


CODE = {'[': 'bracket_left', ']': 'bracket_right', ' ': 'spc', '.': 'dot', ',': 'comma', '-': 'minus', '/': 'slash', '\n': 'ret', ';': 'semicolon', "'": 'apostrophe', '=': 'equal', '\\': 'backslash'}
UP = {'|': 'backslash', '*': '8', '$': '4', '{': 'bracket_left', '}': 'bracket_right', ':': 'semicolon', '?': 'slash', '"': 'apostrophe', '_': 'minus', '!': '1', '%': '5', '&': '7', '(': '9', ')': '0', '+': 'equal', '>': 'dot'}


def text(words):
    for c in words: keys(CODE.get(c) or ('shift+' + UP[c] if c in UP else 'shift+' + c.lower() if c.isupper() else c))


def click(x, y, w, h):
    at = [dict(type='abs', data=dict(axis=a, value=int(v * 32767 / m))) for a, v, m in (('x', x, w), ('y', y, h))]
    qmp(('input-send-event', dict(events=at))); time.sleep(.08)
    for d in (True, False): qmp(('input-send-event', dict(events=[dict(type='btn', data=dict(down=d, button='left'))]))); time.sleep(.05)


def serve():
    jobs = queue.Queue(); done = {}

    class H(http.server.SimpleHTTPRequestHandler):
        def __init__(self, *a, **k): super().__init__(*a, directory=LAB + '/share', **k)
        def log_message(self, *a): pass

        def say(self, data, code=200):
            self.send_response(code); self.send_header('Content-Type', 'text/plain; charset=utf-8'); self.send_header('Content-Length', str(len(data))); self.end_headers(); self.wfile.write(data)

        def do_GET(self):
            p = urllib.parse.urlparse(self.path)
            if p.path == '/next':
                try: j = jobs.get(timeout=30)
                except queue.Empty: return self.say(b'', 204)
                return self.say(json.dumps(j).encode())
            super().do_GET()

        def do_POST(self):
            p = urllib.parse.urlparse(self.path); body = self.rfile.read(int(self.headers.get('Content-Length') or 0)); q = urllib.parse.parse_qs(p.query)
            if p.path == '/run':
                i = str(time.time()); done[i] = box = queue.Queue(); jobs.put(dict(id=i, script=body.decode()))
                try: return self.say(box.get(timeout=float(q.get('t', ['100'])[0])))
                except queue.Empty: return self.say(b'(no answer in time)', 504)
            if p.path == '/done' and q['id'][0] in done: done.pop(q['id'][0]).put(body)
            if p.path == '/put': open(LAB + '/out/' + os.path.basename(q['name'][0]), 'wb').write(body)
            if p.path == '/append': open(LAB + '/out/' + os.path.basename(q['name'][0]), 'ab').write(body)
            self.say(b'')

    http.server.ThreadingHTTPServer(('127.0.0.1', PORT), H).serve_forever()


def run(script, t=100):
    r = urllib.request.Request(f'http://127.0.0.1:{PORT}/run?t={t}', data=script.encode(), method='POST')
    try: return urllib.request.urlopen(r, timeout=t + 10).read().decode('utf8', 'replace')
    except urllib.error.HTTPError as e: return e.read().decode()


if __name__ == '__main__':
    do, *a = sys.argv[1:]
    if do == 'start': start()
    elif do == 'stop': qmp(('system_powerdown', {}))
    elif do == 'kill': qmp(('quit', {}))
    elif do == 'shot': shot(os.path.abspath(a[0]))
    elif do == 'key': keys(*a)
    elif do == 'text': text(a[0])
    elif do == 'click': click(*map(int, a))
    elif do == 'run': print(run(open(a[0]).read() if os.path.exists(a[0]) else a[0], float(a[1]) if len(a) > 1 else 100))
    elif do == 'serve': serve()
