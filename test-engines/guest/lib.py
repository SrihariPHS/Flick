"""Both engines behind one face, the truth about the PC read without either of them, and the reset between runs."""
import ctypes, json, os, queue, shutil, subprocess, sys, threading, time, winreg
from ctypes import wintypes

ROOT = r'C:\te'
WORK = ROOT + r'\work'
NOWIN = 0x08000000  # CREATE_NO_WINDOW
u32, k32 = ctypes.windll.user32, ctypes.windll.kernel32
ctypes.windll.shcore.SetProcessDpiAwareness(2)


# ---------------------------------------------------------------- the engines

class Proc:
    def __init__(self, args, env=None, log='engine'):
        self.p = subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=open(f'{ROOT}\\{log}.err', 'ab'), creationflags=NOWIN, env={**os.environ, **(env or {})}, cwd=ROOT)
        self.lines = queue.Queue()
        threading.Thread(target=self._read, daemon=True).start()

    def _read(self):
        for line in self.p.stdout: self.lines.put(line.decode('utf-8', 'replace'))
        self.lines.put(None)

    def write(self, obj): self.p.stdin.write((json.dumps(obj) + '\n').encode()); self.p.stdin.flush()

    def close(self):
        try: self.p.stdin.close(); self.p.wait(5)
        except Exception: self.p.kill()


class Flick(Proc):
    """Flick's Desk (desktop.rs), fed the same tool calls the model sends it."""
    name = 'A'

    def __init__(self):
        super().__init__([ROOT + r'\flick.exe', '--ignored', '--exact', 'engine_stdio::engine_stdio', '--nocapture', '-q'], env={'FLICK_DATA': ROOT + r'\flickdata'}, log='flick')
        self.n = 0; self.waiting = {}; self.mu = threading.Lock()
        threading.Thread(target=self._route, daemon=True).start()
        self.ready = queue.Queue(); self.waiting[None] = self.ready
        self.ready.get(timeout=60)

    def _route(self):
        while True:
            line = self.lines.get()
            if line is None:
                for q in list(self.waiting.values()): q.put(None)
                return
            if line.startswith('@@'):
                m = json.loads(line[2:])
                q = self.waiting.get(m.get('id'))
                if q: q.put(m)

    def call(self, tool, args, desk=0, background=False, timeout=90):
        with self.mu:
            self.n += 1; i = self.n; q = self.waiting[i] = queue.Queue()
            t = time.perf_counter()
            self.write({'id': i, 'desk': desk, 'native': tool, 'args': args, 'background': background})
        try: m = q.get(timeout=timeout)
        except queue.Empty: return False, f'(no reply in {timeout} s)', (time.perf_counter() - t) * 1000
        ms = (time.perf_counter() - t) * 1000
        if m is None: return False, '(the engine process ended)', ms
        r = m['result']
        return bool(r.get('success')), '\n'.join(c.get('text', '') for c in r.get('contentItems', [])), ms

    def task(self, desk=0): self.call('task', {}, desk)
    def end(self, desk=0): self.call('end', {}, desk)


class Cu(Proc):
    """cu.exe mcp, as an MCP client speaks to it."""
    name = 'B'

    def __init__(self, trace=False):
        super().__init__([ROOT + r'\cu.exe', 'mcp'], env={'CU_TRACE': '1'} if trace else None, log='cu')
        self.n = 0
        self._ask('initialize', {'protocolVersion': '2025-06-18', 'clientInfo': {'name': 'test-engines'}}, 30)

    def _ask(self, method, params, timeout):
        self.n += 1
        self.write({'jsonrpc': '2.0', 'id': self.n, 'method': method, 'params': params})
        end = time.time() + timeout
        while True:
            line = self.lines.get(timeout=max(0.1, end - time.time()))
            if line is None: raise EOFError
            m = json.loads(line)
            if m.get('id') == self.n: return m

    def call(self, tool, args, desk=0, background=False, timeout=90):
        t = time.perf_counter()
        try: m = self._ask('tools/call', {'name': tool, 'arguments': args}, timeout)
        except queue.Empty: return False, f'(no reply in {timeout} s)', (time.perf_counter() - t) * 1000
        except EOFError: return False, '(the engine process ended)', (time.perf_counter() - t) * 1000
        ms = (time.perf_counter() - t) * 1000
        r = m.get('result') or {}
        text = '\n'.join(c.get('text', '') for c in r.get('content', []) if c.get('type') == 'text') or json.dumps(m.get('error'))
        return not (r.get('isError') or 'error' in m), text, ms

    def task(self, desk=0): pass
    def end(self, desk=0): pass


ENGINES = {'A': Flick, 'B': Cu}


# ---------------------------------------------------------------- truth, asked of Windows itself

def _text(h, f):
    b = ctypes.create_unicode_buffer(512); f(h, b, 512); return b.value


u32.GetForegroundWindow.restype = wintypes.HWND
for _f in (u32.GetWindowTextW, u32.GetClassNameW): _f.argtypes = [wintypes.HWND, wintypes.LPWSTR, ctypes.c_int]
u32.GetWindowThreadProcessId.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.DWORD)]
u32.IsWindowVisible.argtypes = [wintypes.HWND]
u32.PostMessageW.argtypes = [wintypes.HWND, wintypes.UINT, wintypes.WPARAM, wintypes.LPARAM]


def title(h): return _text(h, u32.GetWindowTextW)
def cls(h): return _text(h, u32.GetClassNameW)


def pid_of(h):
    p = wintypes.DWORD(); u32.GetWindowThreadProcessId(h, ctypes.byref(p)); return p.value


def windows():
    out = []
    @ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, wintypes.LPARAM)
    def each(h, _):
        if u32.IsWindowVisible(h) and title(h): out.append((h, title(h), cls(h), pid_of(h)))
        return True
    u32.EnumWindows(each, 0)
    return out


def front():
    h = u32.GetForegroundWindow(); return (h, title(h), cls(h)) if h else (None, '', '')


def procs():
    out = subprocess.run(['tasklist', '/fo', 'csv', '/nh'], capture_output=True, text=True, creationflags=NOWIN).stdout
    return [l.split('","')[0].strip('"').lower() for l in out.splitlines() if l]


def kill(*names):
    for n in names: subprocess.run(['taskkill', '/f', '/im', n], capture_output=True, creationflags=NOWIN)


def ps(script, timeout=40):
    """A .NET UI Automation question, asked by a process that has nothing to do with either engine."""
    pre = "[Console]::OutputEncoding=[Text.Encoding]::UTF8; Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes; $A=[System.Windows.Automation.AutomationElement]; $all=[System.Windows.Automation.Condition]::TrueCondition; "
    r = subprocess.run(['powershell', '-NoProfile', '-Command', pre + script], capture_output=True, creationflags=NOWIN, timeout=timeout)
    return r.stdout.decode('utf-8', 'replace').strip()


def uia_names(window_title_part):
    """Every name in the window whose title contains this."""
    return ps(f"$w=$A::RootElement.FindAll('Children',$all) | ?{{$_.Current.Name -like '*{window_title_part}*'}} | select -First 1; if($w){{$w.FindAll('Descendants',$all) | %{{$_.Current.Name}} | ?{{$_}}}}")


# ---------------------------------------------------------------- reset

def close_windows(klass):
    for h, _, c, _ in windows():
        if c == klass: u32.PostMessageW(h, 0x10, 0, 0)  # WM_CLOSE


def _rm(path):
    for _ in range(20):
        shutil.rmtree(path, ignore_errors=True)
        if not os.path.exists(path): return
        time.sleep(0.2)


def edge_window(path):
    """Edge opens maximized, restores nothing and does not think it crashed (it was killed by the reset before)."""
    try:
        with open(path, encoding='utf-8') as f: p = json.load(f)
    except (OSError, ValueError): return
    p.setdefault('browser', {})['window_placement'] = {'left': 0, 'top': 0, 'right': 800, 'bottom': 552, 'maximized': True, 'work_area_left': 0, 'work_area_top': 0, 'work_area_right': 800, 'work_area_bottom': 552}
    p.setdefault('profile', {}).update(exit_type='Normal', exited_cleanly=True)
    p.setdefault('session', {})['restore_on_startup'] = 5
    with open(path, 'w', encoding='utf-8') as f: json.dump(p, f)


def reset():
    """Every run starts from the same PC: the apps the jobs use are shut, and what they would bring back is gone."""
    kill('notepad.exe', 'CalculatorApp.exe', 'msedge.exe', 'SystemSettings.exe')
    close_windows('CabinetWClass'); close_windows('#32770')
    local = os.environ['LOCALAPPDATA']
    state = local + r'\Packages\Microsoft.WindowsNotepad_8wekyb3d8bbwe\LocalState'
    _rm(state + r'\TabState'); _rm(state + r'\WindowState')
    _rm(local + r'\Microsoft\Edge\User Data\Default\Sessions')
    edge_window(local + r'\Microsoft\Edge\User Data\Default\Preferences')
    _rm(WORK); os.makedirs(WORK, exist_ok=True)
    for _ in range(40):
        if not {'notepad.exe', 'calculatorapp.exe', 'msedge.exe', 'systemsettings.exe'} & set(procs()) and not [1 for w in windows() if w[2] == 'CabinetWClass']: break
        time.sleep(0.25)
    u32.SystemParametersInfoW(0x2001, 0, 0, 0)  # no foreground lock timeout: both engines may bring a window up
    time.sleep(0.8)


def once():
    """Settings for the whole session, so that Edge shows no first-run pages and restores nothing."""
    try:
        with winreg.CreateKey(winreg.HKEY_CURRENT_USER, r'Software\Policies\Microsoft\Edge') as k:
            for n, v in (('HideFirstRunExperience', 1), ('RestoreOnStartup', 5), ('TranslateEnabled', 0), ('PasswordManagerEnabled', 0), ('AutofillAddressEnabled', 0), ('StartupBoostEnabled', 0), ('BackgroundModeEnabled', 0)):
                winreg.SetValueEx(k, n, 0, winreg.REG_DWORD, v)
    except OSError as e: print('policy not set', e)
