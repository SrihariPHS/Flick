"""Drives FlickFixture through Flick's engine. Run it with test/engine-test.sh."""
import ctypes, json, os, re, subprocess, sys, threading, time
cu, app, sink = sys.argv[1:]
LOG = os.environ['FLICK_FIXTURE_LOG']
subprocess.run(['pkill', '-f', os.path.realpath(app) + '/'])
subprocess.run(['open', '-g', '--env', 'FLICK_FIXTURE_LOG=' + LOG, app], check=True); time.sleep(1.5)
engine = subprocess.Popen([cu, 'mcp'], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
count = failed = 0
def tool(name, **args):
    global count; count += 1
    print(json.dumps(dict(jsonrpc='2.0', id=count, method='tools/call', params=dict(name=name, arguments=args))), file=engine.stdin, flush=True)
    began = time.time(); reply = json.loads(engine.stdout.readline())['result']
    return '\n'.join(c.get('text', '') for c in reply['content']), bool(reply.get('isError')), (time.time() - began) * 1000
def act(*steps): return tool('act', app='FlickFixture', steps=list(steps))
def log(): time.sleep(.2); return json.load(open(LOG))
def front(): return next((l.split(' [')[0] for l in tool('apps')[0].splitlines() if l.endswith(' front')), '?')
def check(ok, what, detail=''):
    global failed; failed += not ok
    print(('ok   ' if ok else 'FAIL ') + what + ('' if ok else '\n     ' + str(detail)[:900]))
def one(name, role=''):
    """The ID of a control, as a model would find it."""
    for line in tool('state', app='FlickFixture')[0].splitlines():
        found = re.match(r'(e\d+) (\w+)(?:\[[^\]]*\])? (?:= )?"([^"]*)"', line)
        if found and found[3] == name and (not role or found[2] == role): return found[1]

mine = front()
view = tool('state', app='FlickFixture'); check('PopUpButton' in view[0], 'the test app can be read', view)
pop = re.search(r'(e\d+) PopUpButton', view[0])[1]; slide = re.search(r'(e\d+) Slider', view[0])[1]; tick = re.search(r'(e\d+) CheckBox', view[0])[1]
o = act({'set': pop, 'value': 'Extra Large'}); check(log()['size'] == 'Extra Large', f'a pop-up takes the option asked for ({o[2]:.0f} ms)', o)
o = act({'set': pop, 'value': 'Huge'}); check(o[1] and 'Medium' in o[0] and log()['size'] == 'Extra Large', 'a missing option is an error that lists the real ones', o)
o = act({'set': pop, 'value': 'small'}); check(log()['size'] == 'Small', 'whatever its capitals', o)
for value in (70, '35'):
    o = act({'set': slide, 'value': value}); check(abs(log()['volume'] - float(value)) < 1.5, f'a slider goes to {value}', (o, log()['volume']))
o = act({'set': slide, 'value': 400}); check(o[1] and '100' in o[0], 'a number out of range is refused with the range', o)
for _ in range(2): o = act({'set': tick, 'value': True}); check(log()['agree'] is True, 'a checkbox is switched on, and stays on', o)
o = act({'set': 'Size', 'value': 'Large'}, {'set': 'Volume', 'value': 45}); now = log(); check(now['size'] == 'Large' and abs(now['volume'] - 45) < 1.5 and one('Size', 'PopUpButton') == pop and one('Volume', 'Slider') == slide, 'controls answer to the text beside them', (o, now['size'], now['volume']))
steps = one('Count 0', 'Incrementor'); o = act({'set': 'Count', 'value': 3}); check(log()['count'] == 3 and one('Count 3', 'Incrementor') == steps, 'a stepper counts to 3 and stays the same control', (o, log()['count'], tool('state', app='FlickFixture')[0][:900]))
o = act({'click': 'decrement'}); check(log()['count'] == 2, 'its arrows have names', o)
o = act({'set': one('Context Area'), 'value': 'x'}); check(o[1], 'setting a plain text is an error', o)
o = act({'set': tick, 'value': 'false'}); check(log()['agree'] is False, 'and off', o)
o = act({'double_click': one('Item 5')}); now = log(); check(now['row'] == 5 and now['rowDouble'] == 5, 'a double click opens a row', (o, now['row'], now['rowDouble']))
o = act({'right_click': one('Context Area')}); check('Archive' in o[0], 'a right click shows its menu', o)
o = act({'click': 'Archive'}); check(log()['status'] == 'Archived', 'and an item can be chosen', o)
act({'right_click': one('Context Area')}); time.sleep(1.2); o = tool('state', app='FlickFixture'); check('MenuItem "Archive"' in o[0], 'a menu stays open until something is chosen', o[0][-400:]); o = act({'key': 'escape'}); check('- MenuItem "Archive"' in o[0], 'and Escape closes it', o)
o = act({'right_click': 'Hold here'}); check('MenuItem "Archive"' in o[0] and o[2] < 2500, f'words that are only drawn are found in the picture ({o[2]:.0f} ms)', o); act({'click': 'Duplicate'})
o = act({'right_click': one('Context Area')}, {'click': 'Archive'}); check(not o[1], 'both in one go', o)
o = act({'set': one('Full name', 'TextField') or 'Full name', 'value': 'Ada'}); check(log()['name'] == 'Ada', 'a text field still takes text', o)
o = act({'click': 'Item 640'}); check(log()['row'] == 640 and o[2] < 2500, f'a row far down a long list is found by its name ({o[2]:.0f} ms)', o)
save = one('Load Data', 'Button'); act({'click': 'Open Sheet'}); time.sleep(.6); o = tool('state', app='FlickFixture')
check('Sheet field' in o[0] and 'text recognized' not in o[0], 'a small dialog is read as it is', o)
o = act({'set': one('Sheet field'), 'value': 'hi'}, {'click': 'Confirm Sheet'}); time.sleep(.5); check(log()['status'] == 'Confirmed hi' and one('Load Data', 'Button') == save, 'and what was behind it keeps its IDs', o)
o = act({'click': 'Load Data'}); time.sleep(1.6); check(log()['status'].startswith('Loaded'), 'a plain click still presses once', (o, log()['status']))

# A person typing in their own app, as real key presses, while Flick works behind it.
cg = ctypes.CDLL('/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices')
cg.CGEventCreateKeyboardEvent.restype = ctypes.c_void_p; cg.CGEventCreateKeyboardEvent.argtypes = [ctypes.c_void_p, ctypes.c_uint16, ctypes.c_bool]
cg.CGEventPost.argtypes = [ctypes.c_uint32, ctypes.c_void_p]
def press(code):
    for down in (True, False): cg.CGEventPost(0, cg.CGEventCreateKeyboardEvent(None, code, down)); time.sleep(.02)
mine_log = os.path.dirname(LOG) + '/mine.txt'
mine_app = subprocess.Popen([sink, mine_log]); time.sleep(2)
stop = threading.Event(); typed = [0]
def person():
    while not stop.is_set():
        press(0); typed[0] += 1; time.sleep(2.2 if typed[0] % 12 == 0 else .06)  # the letter a, with a pause now and then
worker = threading.Thread(target=person); worker.start(); time.sleep(.5)
outs = [act({'set': pop, 'value': 'Medium'}, {'set': slide, 'value': 60}, {'click': one('Search items', 'TextField') or 'Search items'}, {'type': 'zebra'}) ,
        act({'double_click': one('Item 3')}), act({'click': 'Load Data'})]
stop.set(); worker.join(); now = log(); wrote = open(mine_log).read().split('\n', 1)[1]
check(all(not o[1] for o in outs) and now['size'] == 'Medium' and abs(now['volume'] - 60) < 1.5 and now['rowDouble'] == 3, 'work behind goes on while you type', (outs, now['size'], now['rowDouble']))
check(now['search'] == 'zebra', 'nothing you type ends up in it', now['search'])
check(wrote == 'a' * typed[0], f'and all {typed[0]} of your letters land in your own app', wrote)
mine_app.terminate(); time.sleep(.5)
if mine != 'KeySink': subprocess.run(['open', '-a', mine]); time.sleep(.6)
check(front() == mine, f'{mine} stayed in front the whole time', front())
engine.terminate(); print(f'{failed} failed' if failed else 'all passed'); sys.exit(bool(failed))
