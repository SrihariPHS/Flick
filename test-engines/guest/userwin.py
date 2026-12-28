"""Stands in for the person at the PC: their own window, maximized, which they keep typing into with real key events.
It notes every time another window comes to the front, for how long, and whether every key reached their window.
    pythonw userwin.py OUT.json STOPFILE        (writes OUT.json.ready once it is in front and typing)"""
import ctypes, json, os, sys, threading, time
from ctypes import wintypes

out, stop = sys.argv[1], sys.argv[2]
u32 = ctypes.windll.user32
ctypes.windll.shcore.SetProcessDpiAwareness(2)
u32.CreateWindowExW.restype = wintypes.HWND
u32.CreateWindowExW.argtypes = [wintypes.DWORD, wintypes.LPCWSTR, wintypes.LPCWSTR, wintypes.DWORD] + [ctypes.c_int] * 4 + [wintypes.HWND, ctypes.c_void_p, ctypes.c_void_p, ctypes.c_void_p]
u32.GetForegroundWindow.restype = wintypes.HWND
u32.GetWindowTextW.argtypes = [wintypes.HWND, wintypes.LPWSTR, ctypes.c_int]
u32.SendMessageW.argtypes = [wintypes.HWND, wintypes.UINT, wintypes.WPARAM, wintypes.LPARAM]

EDIT = u32.CreateWindowExW(0, 'EDIT', 'MY OWN WINDOW', 0x00CF0000 | 0x10000000 | 0x4 | 0x40, 0, 0, 800, 552, None, None, None, None)
u32.SendMessageW(EDIT, 0xC5, 1 << 20, 0)  # EM_SETLIMITTEXT
u32.ShowWindow(wintypes.HWND(EDIT), 3)


class MOUSE(ctypes.Structure): _fields_ = [('dx', wintypes.LONG), ('dy', wintypes.LONG), ('data', wintypes.DWORD), ('flags', wintypes.DWORD), ('time', wintypes.DWORD), ('extra', ctypes.c_size_t)]
class KEY(ctypes.Structure): _fields_ = [('vk', wintypes.WORD), ('scan', wintypes.WORD), ('flags', wintypes.DWORD), ('time', wintypes.DWORD), ('extra', ctypes.c_size_t)]
class U(ctypes.Union): _fields_ = [('mi', MOUSE), ('ki', KEY)]
class INPUT(ctypes.Structure): _fields_ = [('type', wintypes.DWORD), ('u', U)]


def send(*inputs):
    a = (INPUT * len(inputs))(*inputs); u32.SendInput(len(inputs), a, ctypes.sizeof(INPUT))


def key(vk, up=False): return INPUT(1, U(ki=KEY(vk, u32.MapVirtualKeyW(vk, 0), 2 if up else 0, 0, 0)))


events, sent, started = [], [], threading.Event()
def title(h):
    b = ctypes.create_unicode_buffer(200); u32.GetWindowTextW(h, b, 200); return b.value


# Who really has the front, asked every 2 ms. (The system's "foreground changed" event also fires when a window only asked.)
class GUI(ctypes.Structure): _fields_ = [('size', wintypes.DWORD), ('flags', wintypes.DWORD)] + [(n, wintypes.HWND) for n in ('active', 'focus', 'capture', 'menu', 'move', 'caret')] + [('rc', wintypes.RECT)]


def cls(h):
    b = ctypes.create_unicode_buffer(80); u32.GetClassNameW(wintypes.HWND(h), b, 80); return b.value


# Keys go to whatever has the keyboard, which is not always the window in front.
elsewhere = []  # [when it began, how long, what had the keyboard]


def focus(now, open_):
    g = GUI(); g.size = ctypes.sizeof(g); ok = u32.GetGUIThreadInfo(0, ctypes.byref(g))
    mine = ok and g.focus == EDIT and not g.flags & 4  # 4: a menu has the keys
    if not mine and not open_: return (now, f'{cls(g.focus) if g.focus else "nothing"} "{title(g.focus) if g.focus else ""}" flags={g.flags}'[:80])
    if mine and open_: elsewhere.append((open_[0], round((now - open_[0]) * 1000), open_[1])); return None
    return open_


def watcher():
    open_ = None
    was = True
    while not done.is_set():
        h = u32.GetForegroundWindow(); mine = h == EDIT
        if started.is_set() and mine != was: events.append((time.perf_counter(), mine, title(h)[:60] if h else '(nothing)')); was = mine
        if started.is_set(): open_ = focus(time.perf_counter(), open_)
        time.sleep(0.002)
    if open_: elsewhere.append((open_[0], round((time.perf_counter() - open_[0]) * 1000), open_[1] + ' (to the end)'))


done = threading.Event()
ctypes.windll.winmm.timeBeginPeriod(1)
threading.Thread(target=watcher, daemon=True).start()


def typist():
    # A click in the middle of the window, as a person would, so that it really has the front and the keyboard.
    time.sleep(0.5)
    u32.SetCursorPos(400, 300)
    send(INPUT(0, U(mi=MOUSE(0, 0, 0, 2, 0, 0))), INPUT(0, U(mi=MOUSE(0, 0, 0, 4, 0, 0))))
    time.sleep(0.5)
    if u32.GetForegroundWindow() != EDIT:
        send(key(0x12), key(0x12, True)); u32.SetForegroundWindow(wintypes.HWND(EDIT)); time.sleep(0.5)
    started.set()
    open(out + '.ready', 'w').write('yes' if u32.GetForegroundWindow() == EDIT else 'no')
    n = 0
    while not os.path.exists(stop) and n < 3000:
        ch = 'abcdefghij'[n % 10]
        send(key(ord(ch.upper())), key(ord(ch.upper()), True)); sent.append((time.perf_counter(), ch))
        n += 1; time.sleep(0.08)
    time.sleep(5); done.set()  # long enough for keys that are only late to arrive, so that lost means lost
    u32.PostThreadMessageW(main, 0x12, 0, 0)  # WM_QUIT


main = ctypes.windll.kernel32.GetCurrentThreadId()
threading.Thread(target=typist, daemon=True).start()
msg = wintypes.MSG()
arrived_at = []  # when each key reached the window
while u32.GetMessageW(ctypes.byref(msg), None, 0, 0) > 0:
    if msg.message == 0x100 and 0x41 <= msg.wParam <= 0x4A: arrived_at.append(time.perf_counter())
    u32.TranslateMessage(ctypes.byref(msg)); u32.DispatchMessageW(ctypes.byref(msg))

buf = ctypes.create_unicode_buffer(1 << 16)
u32.GetWindowTextW(EDIT, buf, 1 << 16)
got, want = buf.value, ''.join(c for _, c in sent)
# Keys that arrived, matched in order.
i = 0
for c in got:
    j = want.find(c, i)
    if j >= 0: i = j + 1
away, since, who = [], None, ''
for t, mine, name in events:
    if not mine and since is None: since, who = t, name
    elif mine and since is not None: away.append((round((t - since) * 1000), who)); since = None
if since is not None: away.append((round((time.perf_counter() - since) * 1000), who + ' (and never gave it back)'))
matched = sum(1 for _ in got if _ in 'abcdefghij')
json.dump({'sent': len(want), 'arrived': matched, 'lost': len(want) - matched, 'stray': ''.join(c for c in got if c not in 'abcdefghij')[:80], 'exact': got == want,
           'focus_elsewhere_ms': sum(e[1] for e in elsewhere), 'focus_elsewhere': [e[1:] for e in elsewhere][:12],
           # Only when every key arrived can the n-th in be matched with the n-th sent.
           'latest_key_ms': round(max((a - t for a, (t, _) in zip(arrived_at, sent)), default=0) * 1000) if len(arrived_at) == len(sent) else None,
           'times_away': len(away), 'away_ms': sum(a for a, _ in away), 'longest_ms': max([a for a, _ in away], default=0), 'away': away[:12]}, open(out, 'w'))
