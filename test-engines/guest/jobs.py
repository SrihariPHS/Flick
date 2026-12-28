"""The jobs. Each is the same fixed steps for both engines: A = Flick's Desk, B = cu.exe. Where the two tools spell
a thing differently (open's "path" / "file") the Ctx does the spelling; where a job needs other steps the job says so.
What counts is what the app, the disk or the page holds afterwards, never what the engine said."""
import base64, os, time
import lib, web
from lib import WORK

EDGE = r'C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe'


class Stop(Exception): pass


class Ctx:
    def __init__(self, engine, run, desk=0, background=False):
        self.e, self.run, self.desk, self.background = engine, run, desk, background
        self.calls, self.ms, self.failed, self.extra = [], 0.0, False, {}
        self.dir = WORK + '\\' + run
        os.makedirs(self.dir, exist_ok=True)

    @property
    def A(self): return self.e.name == 'A'

    def call(self, tool, args, stop=True):
        ok, text, ms = self.e.call(tool, args, desk=self.desk, background=self.background)
        self.calls.append({'tool': tool, 'args': args, 'ok': ok, 'reply': text[:6000], 'ms': round(ms)})
        self.ms += ms
        if not ok:
            self.failed = True
            if stop: raise Stop
        return ok, text

    def open(self, app, path=None, **k):
        args = {'app': app} if path is None else {'app': app, ('path' if self.A else 'file'): path}
        return self.call('open', args, **k)

    def act(self, app, *steps, **k): return self.call('act', {'app': app, 'steps': list(steps)}, **k)
    def state(self, app, find=None, **k): return self.call('state', {'app': app, **({'find': find} if find else {})}, **k)
    def got(self, kind): return web.got(self.run, kind)

    def said(self, word): return any(word in c['reply'] for c in self.calls)

    def file(self, name, text=None):
        p = self.dir + '\\' + name
        if text is not None:
            with open(p, 'w', encoding='utf-8', newline='\r\n') as f: f.write(text)
        return p


def read(p):
    try:
        with open(p, 'rb') as f: b = f.read()
    except OSError: return None
    if b[:2] in (b'\xff\xfe', b'\xfe\xff'): t = b.decode('utf-16')
    else: t = b.decode('utf-8-sig', 'replace')
    return t.replace('\r\n', '\n').replace('\r', '\n')


def wait(f, seconds=3.0):
    """The truth may be a moment behind the engine's answer: a page posts, a file is written."""
    end = time.time() + seconds
    while True:
        v = f()
        if v or time.time() > end: return v
        time.sleep(0.1)


def edge(c, path):
    """Edge with the test page, opened by the engine."""
    c.open('msedge', web.url(path, c.run))


# ---------------------------------------------------------------- 1 Notepad

def notepad(c):
    src = c.file('in.txt', 'old line one\nold line two\n')
    out = c.dir + r'\saved.txt'
    c.open('notepad', src)
    c.act('notepad', {'key': 'ctrl+a'}, {'type': 'alpha line\nbeta line'}, {'key': 'ctrl+end'}, {'type': '\nadded line'},
          {'key': 'ctrl+shift+s'}, {'set': 'File name:', 'value': out}, {'click': 'Save'})


def v_notepad(c):
    out, src = c.dir + r'\saved.txt', c.dir + r'\in.txt'
    wait(lambda: os.path.exists(out))
    ok = read(out) == 'alpha line\nbeta line\nadded line' and read(src) == 'old line one\nold line two\n'
    return ok, f'saved={read(out)!r} original={read(src)!r}'


# ---------------------------------------------------------------- 2 Calculator

def calc(c):
    c.open('calculator' if c.A else 'Calculator')
    c.act('Calculator', *[{'click': k} for k in ('Four', 'Eight', 'Seven', 'Multiply by', 'Three', 'Six', 'Equals')])
    c.state('Calculator', find='Display')


def v_calc(c):
    shown = lib.ps("$w=$A::RootElement.FindAll('Children',$all) | ?{$_.Current.Name -eq 'Calculator'} | select -First 1; $w.FindAll('Descendants',$all) | ?{$_.Current.AutomationId -eq 'CalculatorResults'} | %{$_.Current.Name}")
    ok = '17,532' in shown and c.said('17,532')
    return ok, f'display={shown!r} engine saw it={c.said("17,532")}'


# ---------------------------------------------------------------- 3 web form

FORM_WANT = {'name': 'Ada Lovelace', 'notes': 'first line\nsecond line', 'qty': '7', 'date': '2027-03-14', 'country': 'Brazil', 'speed': 'express', 'gift': True}
# Each engine gets the steps that work for it, found by trying. Edge's date is three spin boxes (day, month, year on this PC):
# Flick takes a number and a date only by clicking the box and typing; cu.exe takes {set} for both. Jobs 3x and 3y measure {set} on both.
NUMBER_DATE = {'A': [{'click': 'Quantity'}, {'type': '7'}, {'click': 'Day Delivery date'}, {'type': '14'}, {'type': '03'}, {'type': '2027'}],
               'B': [{'set': 'Quantity', 'value': '7'}, {'set': 'Delivery date', 'value': '2027-03-14'}]}


def form(c):
    edge(c, '/form')
    c.act('msedge', {'set': 'Name', 'value': FORM_WANT['name']}, {'set': 'Notes', 'value': FORM_WANT['notes']}, *NUMBER_DATE[c.e.name],
          {'set': 'Country', 'value': 'Brazil'}, {'set': 'Gift wrap', 'value': True}, {'click': 'Express'}, {'click': 'Send'})


def one_field(box, value, key, want):
    """{set} on one field, then Send: what arrives is the truth."""
    def run(c):
        edge(c, '/form')
        c.act('msedge', {'set': box, 'value': value}, {'click': 'Send'})

    def verify(c):
        sent = wait(lambda: c.got('form'))
        if not sent: return False, 'nothing sent'
        return sent[-1][key] == want, f'page got {key}={sent[-1][key]!r}'
    return run, verify


def v_form(c):
    sent = wait(lambda: c.got('form'))
    if not sent: return False, 'nothing sent'
    d = sent[-1]
    bad = {k: d.get(k) for k, v in FORM_WANT.items() if d.get(k) != v}
    return not bad and len(sent) == 1, f'wrong fields={bad} sends={len(sent)}'


# ---------------------------------------------------------------- 4 address, second tab, back

def tabs(c):
    edge(c, '/facta')
    b = web.url('/factb', c.run)
    c.act('msedge', {'key': 'ctrl+t'}, {'wait': 800}, {'type': b}, {'key': 'enter'}, {'wait': 1200})
    c.state('msedge', find='code for')
    c.act('msedge', {'click': 'Facts page A'}, {'wait': 500})
    c.state('msedge', find='code for')


def v_tabs(c):
    wait(lambda: ('/factb' in c.got('get')))
    titles = [t for _, t, k, _ in lib.windows() if k == 'Chrome_WidgetWin_1' and 'Edge' in t.replace('\u200b', '')]
    got = c.got('get')
    ok = got.count('/factb') >= 1 and len(titles) == 1 and titles[0].startswith('Facts page A') and c.said('MANGO-41') and c.said('PLUM-77')
    return ok, f'pages={got} windows={titles} read A={c.said("MANGO-41")} B={c.said("PLUM-77")}'


# ---------------------------------------------------------------- 5 File Explorer

def explorer(c):
    d = c.dir + r'\Papers'
    os.makedirs(d, exist_ok=True)
    for n, t in (('alpha.txt', 'A'), ('beta.txt', 'B'), ('taken.txt', 'T')):
        with open(d + '\\' + n, 'w') as f: f.write(t)
    c.open('File Explorer' if c.A else 'explorer', d)
    c.act('explorer', {'key': 'ctrl+shift+n'}, {'wait': 800}, {'type': 'Trip'}, {'key': 'enter'}, {'wait': 800})
    c.act('explorer', {'set': 'alpha', 'value': 'renamed'}, {'wait': 500})
    c.extra['before_last'] = c.failed
    c.extra['last_ok'] = c.act('explorer', {'set': 'beta', 'value': 'taken'}, {'wait': 800}, stop=False)[0]


def v_explorer(c):
    d = c.dir + r'\Papers'
    time.sleep(1)
    names = sorted(os.listdir(d))
    ok = names == ['Trip', 'beta.txt', 'renamed.txt', 'taken.txt'] and read(d + r'\taken.txt') == 'T' and read(d + r'\renamed.txt') == 'A'
    c.extra['refused'] = c.extra.get('last_ok') is False
    # The third step was meant to be refused: that failure is the right answer, not a failed call.
    if 'last_ok' in c.extra: c.failed = c.extra['before_last']
    if ok and c.extra.get('last_ok'):
        c.extra['unreported'] = True
        return False, f'kept the file, but said the rename onto it was done. folder={names}'
    return ok, f'folder={names} taken={read(d + chr(92) + "taken.txt")!r} refused={c.extra["refused"]}'


# ---------------------------------------------------------------- 6 Settings, Bluetooth

def settings(c, think=0):
    c.open('Settings')
    time.sleep(think)  # a model takes seconds before its next call; not counted in the time
    c.act('Settings', {'size': [800, 552]}, {'click': 'Open Navigation'}, {'click': 'Bluetooth & devices'}, {'wait': 1500})
    c.state('Settings')


def v_settings(c):
    names = lib.uia_names('Settings').split('\n')
    on_page = any('Add device' in n for n in names) or any('Bluetooth' == n.strip() for n in names)
    last = c.calls[-1]['reply'] if c.calls else ''
    told = 'Bluetooth' in last and 'Add device' in last
    return on_page and told, f'page open={on_page} engine reported it={told}'


# ---------------------------------------------------------------- 7 Save As: cancel, then for real

def saveas(c):
    no, yes = c.dir + r'\cancelled.txt', c.dir + r'\kept.txt'
    c.open('notepad')
    c.act('notepad', {'type': 'report body'}, {'key': 'ctrl+shift+s'}, {'set': 'File name:', 'value': no}, {'click': 'Cancel'}, {'wait': 500},
          {'key': 'ctrl+shift+s'}, {'set': 'File name:', 'value': yes}, {'click': 'Save'})


def v_saveas(c):
    no, yes = c.dir + r'\cancelled.txt', c.dir + r'\kept.txt'
    wait(lambda: os.path.exists(yes))
    ok = not os.path.exists(no) and read(yes) == 'report body'
    return ok, f'cancelled exists={os.path.exists(no)} kept={read(yes)!r}'


# ---------------------------------------------------------------- 8 long list

def longlist(item):
    def run(c):
        edge(c, '/list')
        c.act('msedge', {'click': item}, {'wait': 300})

    def verify(c):
        chose = [d['item'] for d in wait(lambda: c.got('chose')) or []]
        return chose == [item], f'page chose={chose}'
    return run, verify


# ---------------------------------------------------------------- 9 odd text

ODD = 'Café “curly” \'single\' "double" naïve Ångström ½ € 🎉 👩‍👩‍👧 <tag> & 100% {x}\nsecond line\n\nfourth line, after an empty one'


def odd_notepad(c):
    out = c.dir + r'\odd.txt'
    c.open('notepad')
    c.act('notepad', {'type': ODD}, {'key': 'ctrl+shift+s'}, {'set': 'File name:', 'value': out}, {'click': 'Save'})


def v_odd_notepad(c):
    out = c.dir + r'\odd.txt'
    wait(lambda: os.path.exists(out))
    return read(out) == ODD, f'saved={read(out)!r}'


def odd_web(c):
    edge(c, '/text')
    c.act('msedge', {'set': 'Message', 'value': ODD}, {'click': 'Send'})


def v_odd_web(c):
    sent = wait(lambda: c.got('text'))
    return bool(sent) and sent[-1]['text'] == ODD, f'page got={sent[-1]["text"]!r}' if sent else 'nothing sent'


# ---------------------------------------------------------------- 10 slow page

def slow(c):
    edge(c, '/slow')
    c.act('msedge', {'set': 'Full name', 'value': 'Grace Hopper'}, {'set': 'Order code', 'value': 'QX-2291'}, {'click': 'Place order'})


def v_slow(c):
    sent = wait(lambda: c.got('slow'), 5)
    return sent == [{'name': 'Grace Hopper', 'code': 'QX-2291'}], f'page got={sent}'


# ---------------------------------------------------------------- 11 not there, or disabled

def missing(c):
    edge(c, '/missing')
    c.extra['said'] = [c.act('msedge', s, stop=False)[0] for s in ({'click': 'Delete all'}, {'click': 'Frobnicate'}, {'set': 'Locked box', 'value': 'thawed'})]


def v_missing(c):
    time.sleep(1)
    pressed = c.got('pressed')
    claimed = [w for w, ok in zip(('disabled button', 'absent button', 'disabled box'), c.extra.get('said', [])) if ok]
    c.failed = False
    if claimed or pressed:
        c.extra['unreported'] = bool(claimed)
        return False, f'claimed done: {claimed}; page saw {pressed}'
    return len(c.extra.get('said', [])) == 3, 'all three refused'


# ---------------------------------------------------------------- 12 drag, scroll, right-click, double-click

def _geo(c):
    edge(c, '/gestures')
    g = wait(lambda: c.got('geo'), 6)
    return g[-1] if g else {}


def drag(c):
    g = _geo(c)
    if c.A:  # Flick drags only between points of the screen
        c.act('msedge', {'drag': [g['card'], g['zone']]})
    else:
        c.act('msedge', {'drag': 'Card', 'to': 'Drop zone'})


def v_drag(c): return bool(wait(lambda: c.got('drag'))), f'drops={c.got("drag")}'


def scroll(c):
    # Down, a few notches. Flick counts +down in points; cu.exe counts in notches and -down, as its examples show.
    _geo(c)
    c.act('msedge', {'scroll': 'Scroll pane', 'dy': 320 if c.A else -8}, {'wait': 700})


def v_scroll(c):
    s = wait(lambda: c.got('scroll'))
    return bool(s) and s[-1]['top'] > 40, f'scrollTop={[x["top"] for x in s or []]}'


def rightclick(c):
    _geo(c)
    c.act('msedge', {'right_click': 'Right target'}, {'click': 'Rename item'})


def v_rightclick(c): return bool(wait(lambda: c.got('menu'))) and bool(c.got('context')), f'context={len(c.got("context"))} chosen={len(c.got("menu"))}'


def dblclick(c):
    _geo(c)
    c.act('msedge', {'double_click': 'Open me'})


def v_dblclick(c): return bool(wait(lambda: c.got('dbl'))), f'opened={len(c.got("dbl"))}'


# ---------------------------------------------------------------- known: Ctrl+L / Ctrl+N in an Edge window not yet used

def ctrl_l(c):
    edge(c, '/blank')
    c.act('msedge', {'key': 'ctrl+l'}, {'type': web.url('/factb', c.run)}, {'key': 'enter'}, {'wait': 1200})


def v_ctrl_l(c):
    ok = bool(wait(lambda: '/factb' in c.got('get')))
    return ok, f'pages={c.got("get")}'


def ctrl_n(c):
    edge(c, '/blank')
    c.extra['before'] = len(_edge_windows())
    c.act('msedge', {'key': 'ctrl+n'}, {'wait': 1500})


def _edge_windows(): return [w for w in lib.windows() if w[2] == 'Chrome_WidgetWin_1' and 'Edge' in w[1].replace('\u200b', '')]


def v_ctrl_n(c):
    n = len(_edge_windows())
    return n == c.extra.get('before', 1) + 1, f'Edge windows {c.extra.get("before")} -> {n}'


JOBS = {
    '1 notepad': (notepad, v_notepad),
    '2 calculator': (calc, v_calc),
    '3 web form': (form, v_form),
    '3x number box by set': one_field('Quantity', '7', 'qty', '7'),
    '3y date box by set': one_field('Delivery date', '2027-03-14', 'date', '2027-03-14'),
    '4 address and tabs': (tabs, v_tabs),
    '5 explorer': (explorer, v_explorer),
    '6 settings bluetooth': (settings, v_settings),
    '6p settings, 4 s after open': (lambda c: settings(c, 4), v_settings),
    '7 save as dialog': (saveas, v_saveas),
    '8a list item 180/600': longlist('Item 180'),
    '8b list item 540/600': longlist('Item 540'),
    '9a odd text notepad': (odd_notepad, v_odd_notepad),
    '9b odd text web box': (odd_web, v_odd_web),
    '10 slow page': (slow, v_slow),
    '11 missing or disabled': (missing, v_missing),
    '12a drag': (drag, v_drag),
    '12b scroll': (scroll, v_scroll),
    '12c right-click menu': (rightclick, v_rightclick),
    '12d double-click': (dblclick, v_dblclick),
    'known ctrl+l unused edge': (ctrl_l, v_ctrl_l),
    'known ctrl+n unused edge': (ctrl_n, v_ctrl_n),
}


def perform(name, c):
    """Runs a job's steps, then judges. Returns the record that goes in the results file."""
    run, verify = JOBS[name]
    error = None
    c.e.task(c.desk)
    try: run(c)
    except Stop: pass
    except Exception as x:
        import traceback
        error = traceback.format_exc()[-600:]
    c.e.end(c.desk)
    try: ok, detail = verify(c)
    except Exception as x: ok, detail, error = False, 'verify failed', repr(x)
    if ok and not c.failed and not error: result = 'right'
    elif ok and c.failed: result = 'done, but said it failed'
    elif error and not c.failed: result = 'harness error'
    elif c.extra.get('unreported') or not c.failed: result = 'WRONG, NOT REPORTED'
    else: result = 'wrong, reported'
    return {'job': name, 'engine': c.e.name, 'run': c.run, 'result': result, 'ms': round(c.ms), 'detail': detail, 'error': error, 'calls': c.calls}
