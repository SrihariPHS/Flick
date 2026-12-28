"""Layer 2: the app behind the person's window, and several jobs at once. Judged by what the apps hold, and by what
userwin.py saw of the person's own window.      pythonw layer2.py OUT RUNS "scenario" [...]     (no names: all)

A (Flick) in the background is its own background mode: state and act by name only; it cannot open apps, press keys or
type, so the harness opens every app for it first. Its several tasks are several Desks in one process, as in the app.
B (cu.exe) is in the background by default; each job is its own `cu mcp` process. "B opens" lets B open the apps too."""
import json, os, subprocess, sys, threading, time, traceback
import lib, web, jobs
from jobs import read, wait

out, runs, names = sys.argv[1], int(sys.argv[2]), sys.argv[3:]
sys.stdout = sys.stderr = open(out + '.log', 'a', encoding='utf-8')
EDGE2 = lib.ROOT + r'\edge2'
CALC = ('Four', 'Eight', 'Seven', 'Multiply by', 'Three', 'Six', 'Equals')


def windows_of(klass=None, part=''):
    return [w for w in lib.windows() if (klass is None or w[2] == klass) and part in w[1]]


def appear(f, seconds=12):
    v = wait(f, seconds)
    if not v: raise RuntimeError('a window did not appear')
    return v[0]


def pop(*args): subprocess.Popen(list(args))


class Job:
    """One of the five. `prepare` is the harness opening the app; `steps` are the engine's calls; `truth` judges."""
    def __init__(self, ctx): self.c = ctx
    app, marks = None, ''
    def opens(self): pass


class Note(Job):
    marks = 'note-in'
    """Notepad: new text of three lines, saved under a new name."""
    def prepare(self):
        self.src = self.c.file('note-in.txt', 'old line one\nold line two\n'); pop('notepad.exe', self.src)
        appear(lambda: windows_of('Notepad', 'note-in')); self.app = 'notepad'

    def opens(self): self.c.open('notepad', self.c.file('note-in.txt', 'old line one\nold line two\n')); self.app = 'notepad'

    def steps(self):
        self.out = self.c.dir + r'\note-out.txt'
        self.c.state(self.app)  # as a model does before its first step; it also wakes a browser's tree
        self.c.act(self.app, {'set': 'Text editor', 'value': 'alpha line\nbeta line\nadded line'}, {'click': 'File'}, {'click': 'Save as'}, {'set': 'File name:', 'value': self.out}, {'click': 'Save'})

    def truth(self):
        wait(lambda: os.path.exists(self.out))
        return read(self.out) == 'alpha line\nbeta line\nadded line', f'saved={read(self.out)!r}'


class Form(Job):
    marks = 'Order form'
    """Edge: a form without its number and date boxes (Flick has no way to fill those in the background)."""
    who, mark, extra = 'Ada Lovelace', 'f', ()

    def url(self): return web.url('/form', self.c.run + self.mark)

    def prepare(self):
        pop(jobs.EDGE, *self.extra, '--no-first-run', '--no-default-browser-check', '--new-window', self.url())
        wait(lambda: web.got(self.c.run + self.mark, 'get'), 15); time.sleep(1.5)
        h = appear(lambda: [w for w in windows_of('Chrome_WidgetWin_1', 'Order form') if w[3] not in self.c.extra.setdefault('pids', set())])
        self.app = str(h[3]); self.c.extra['pids'].add(h[3])

    def opens(self): self.c.open('msedge', self.url()); self.app = 'msedge'

    def steps(self):
        self.c.state(self.app); time.sleep(1)
        self.c.act(self.app, {'set': 'Name', 'value': self.who}, {'set': 'Notes', 'value': 'note of ' + self.who}, {'set': 'Country', 'value': 'Brazil'}, {'set': 'Gift wrap', 'value': True}, {'click': 'Express'}, {'click': 'Send'})

    def truth(self):
        sent = wait(lambda: web.got(self.c.run + self.mark, 'form'))
        want = {'name': self.who, 'notes': 'note of ' + self.who, 'country': 'Brazil', 'gift': True, 'speed': 'express'}
        return len(sent) == 1 and all(sent[0].get(k) == v for k, v in want.items()), f'sent={sent}'


class Form2(Form):
    """A second Edge with a profile of its own."""
    who, mark, extra = 'Grace Hopper', 'g', (f'--user-data-dir={EDGE2}',)

    def opens(self):
        # Neither tool can ask for a profile, so this one is opened by the harness for both.
        self.prepare()


class Calc(Job):
    marks = 'Calculator'
    def prepare(self):
        os.startfile('calculator:'); appear(lambda: windows_of(None, 'Calculator')); time.sleep(1.5); self.app = 'Calculator'

    def opens(self): self.c.open('Calculator'); self.app = 'Calculator'

    def steps(self):
        self.c.act(self.app, *[{'click': k} for k in CALC])
        self.c.state(self.app, find='Display')

    def truth(self):
        shown = lib.ps("$w=$A::RootElement.FindAll('Children',$all) | ?{$_.Current.Name -eq 'Calculator'} | select -First 1; $w.FindAll('Descendants',$all) | ?{$_.Current.AutomationId -eq 'CalculatorResults'} | %{$_.Current.Name}")
        return '17,532' in shown, f'display={shown!r}'


class Files(Job):
    marks = 'Papers'
    """File Explorer: a new folder, a rename, and a rename onto a file that is there, which must be refused."""
    def folder(self):
        self.d = self.c.dir + r'\Papers'; os.makedirs(self.d, exist_ok=True)
        for n, t in (('alpha.txt', 'A'), ('beta.txt', 'B'), ('taken.txt', 'T')):
            with open(self.d + '\\' + n, 'w') as f: f.write(t)

    def prepare(self):
        self.folder(); pop('explorer.exe', self.d); appear(lambda: windows_of('CabinetWClass', 'Papers')); time.sleep(1.5); self.app = 'explorer'

    def opens(self): self.folder(); self.c.open('explorer', self.d); self.app = 'explorer'

    def steps(self):
        self.c.state(self.app)
        # cu.exe can press keys behind, so it does it as in layer 1; Flick cannot, so it goes by the New button.
        if self.c.e.name == 'B': self.c.act(self.app, {'key': 'ctrl+shift+n'}, {'wait': 900}, {'type': 'Trip'}, {'key': 'enter'}, {'wait': 500})
        else: self.c.act(self.app, {'click': 'New'}, {'click': 'Folder'}, {'wait': 900}, {'set': 'New folder', 'value': 'Trip'}, {'wait': 500})
        self.c.act(self.app, {'set': 'alpha', 'value': 'renamed'}, {'wait': 500})
        before = self.c.failed
        self.said_done = self.c.act(self.app, {'set': 'beta', 'value': 'taken'}, {'wait': 800}, stop=False)[0]
        self.c.failed = before

    def truth(self):
        time.sleep(0.5); n = sorted(os.listdir(self.d))
        ok = n == ['Trip', 'beta.txt', 'renamed.txt', 'taken.txt'] and read(self.d + r'\taken.txt') == 'T' and not getattr(self, 'said_done', False)
        return ok, f'folder={n} said the refused rename was done={getattr(self, "said_done", None)}'


class CtrlL(Job):
    """An Edge window nobody has used yet, opened by the engine behind: Ctrl+L, an address, Enter."""
    def opens(self): self.c.open('msedge', web.url('/blank', self.c.run)); self.app = 'msedge'
    def steps(self): self.c.act(self.app, {'key': 'ctrl+l'}, {'type': web.url('/factb', self.c.run)}, {'key': 'enter'}, {'wait': 1200})
    def truth(self):
        got = web.got(self.c.run, 'get'); return '/factb' in got, f'pages={got}'


class CtrlN(CtrlL):
    """The same window: Ctrl+N should open a second one."""
    def count(self): return len([w for w in windows_of('Chrome_WidgetWin_1') if 'Edge' in w[1].replace('\u200b', '')])
    def steps(self):
        self.before = self.count(); self.c.act(self.app, {'key': 'ctrl+n'}, {'wait': 1500})
    def truth(self):
        n = self.count(); return n == getattr(self, 'before', 1) + 1, f'Edge windows {getattr(self, "before", None)} -> {n}'


KINDS = {'ctrll': CtrlL, 'ctrln': CtrlN, 'note': Note, 'form': Form, 'calc': Calc, 'files': Files, 'form2': Form2}
# Several in one and the same Edge, each with a page of its own.
for _n, _who in enumerate(('Ann One', 'Ben Two', 'Cal Three', 'Dee Four', 'Eve Five'), 1):
    KINDS[f's{_n}'] = type(f'Shared{_n}', (Form,), {'who': _who, 'mark': f's{_n}'})


def scenario(spec):
    """'A|B [opens]: job+job+... [front=N] [quiet]'  e.g. 'B opens: note', 'A: note+form', 'B: note+form+calc+files+form2 front=2'"""
    head, rest = spec.split(':')
    k, opens = head.split()[0], 'opens' in head
    parts = rest.split()
    kinds = parts[0].split('+')
    front = int(next((p[6:] for p in parts[1:] if p.startswith('front=')), 0))
    return k, opens, kinds, front


def one(spec, i):
    k, opens, kinds, front = scenario(spec)
    lib.reset(); lib._rm(EDGE2)
    run = f'{k}{i}-{int(time.time()) % 100000}'
    flick = lib.Flick() if k == 'A' else None
    ctxs = [jobs.Ctx(flick or lib.Cu(), f'{run}-{n}', desk=n, background=(k == 'A' and n >= front)) for n in range(len(kinds))]
    for n, c in enumerate(ctxs):
        c.e.call('apps', {}, desk=n)
        if k == 'B' and n < front: c.extra['front'] = True
    todo = [KINDS[x](c) for x, c in zip(kinds, ctxs)]
    pids = set()
    for j in todo: j.c.extra['pids'] = pids
    if not opens:
        for j in todo: j.prepare()
        # "seen": each task reads its window once while it still shows, as when the person switches away mid-task.
        if 'seen' in spec.split(':')[0]:
            for n, j in enumerate(todo):
                lib.u32.SetForegroundWindow  # the app just opened is in front or was last; reading needs no more
                for w in lib.windows():
                    if j.marks in w[1]: lib.u32.ShowWindow(w[0], 9); lib.u32.SetForegroundWindow(w[0])
                time.sleep(0.8); j.c.state(j.app)
    elif any(isinstance(j, Form2) for j in todo):
        next(j for j in todo if isinstance(j, Form2)).prepare()
    # The person sits down, except when some of the jobs are meant to be in front.
    user = None
    stop, seen = lib.WORK + f'\\{run}.stop', lib.WORK + f'\\{run}.user.json'
    if not front:
        user = subprocess.Popen([sys.executable, lib.ROOT + r'\guest\userwin.py', seen, stop])
        if not wait(lambda: os.path.exists(seen + '.ready'), 15) or open(seen + '.ready').read() != 'yes':
            user.kill()  # left alive, it would go on typing into whatever comes next
            raise RuntimeError("the person's window never got the front")
        time.sleep(0.5)

    def work(n, j):
        c = j.c
        try:
            c.e.task(n)
            if opens and not isinstance(j, Form2): j.opens()
            if k == 'B' and n < front:
                call = c.e.call
                c.e.call = lambda tool, args, **kw: call(tool, {**args, 'foreground': True} if tool == 'act' else args, **kw)
            j.steps()
        except jobs.Stop: pass
        except Exception: c.extra['error'] = traceback.format_exc()[-600:]
        finally: c.e.end(n)

    t = time.perf_counter()
    threads = [threading.Thread(target=work, args=(n, j)) for n, j in enumerate(todo)]
    for th in threads: th.start()
    for th in threads: th.join(180)
    total = (time.perf_counter() - t) * 1000
    person = None
    if user:
        time.sleep(0.4); open(stop, 'w').close(); user.wait(30)
        with open(seen) as f: person = json.load(f)
    results = []
    for x, j in zip(kinds, todo):
        try: ok, detail = j.truth()
        except Exception: ok, detail = False, 'not judged: ' + traceback.format_exc()[-300:]
        c = j.c
        r = 'right' if ok and not c.failed else 'done, but said it failed' if ok else 'wrong, reported' if c.failed else 'WRONG, NOT REPORTED'
        if c.extra.get('error'): r = 'harness error'
        results.append({'job': x, 'result': r, 'ms': round(c.ms), 'detail': detail[:400], 'error': c.extra.get('error'), 'calls': c.calls})
    for e in {id(c.e): c.e for c in ctxs}.values(): e.close()
    return {'scenario': spec, 'engine': k, 'run': run, 'ms': round(total), 'person': person, 'results': results}


web.serve(); lib.once()
ALL = [f'{k}: {j}' for j in ('note', 'form', 'files') for k in ('A', 'B', 'B opens')]
with open(out, 'a', encoding='utf-8') as f:
    for i in range(int(os.environ.get('FIRST', '1')), int(os.environ.get('FIRST', '1')) + runs):
        for spec in names or ALL:
            try: r = one(spec, i)
            except Exception:
                r = {'scenario': spec, 'run': str(i), 'error': traceback.format_exc()[-900:], 'results': []}
                lib.kill('pythonw_none')
            f.write(json.dumps(r) + '\n'); f.flush()
            p = r.get('person') or {}
            print(spec, i, [x['result'] for x in r['results']], r.get('ms'), 'away', p.get('times_away'), p.get('away_ms'), 'lost', p.get('lost'), (r.get('error') or '')[-300:], flush=True)
    lib.reset()
print('FINISHED', flush=True)
