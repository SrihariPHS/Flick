"""Exact browser shortcuts, only after foreground control was authorized."""
import os,sys
from freefall.instant import match
from freefall.act.events import plan_events,HeldState
from freefall.commands import parse_line

BROWSERS={'chrome.exe','msedge.exe','brave.exe','firefox.exe','vivaldi.exe','opera.exe'}
SAFE={('control','tab'),('control','shift','tab'),('control','='),('control','-'),('control','0'),('control','t')}

def shortcut(words,exe):
    if exe.lower() not in BROWSERS:return None
    intent=match(words,platform='windows',app=exe[:-4])
    if not intent or intent.kind!='press' or intent.keys not in SAFE or intent.count!=1:return None
    return intent.keys

def browser_task(words,stop):
    if sys.platform!='win32':return None
    import win32api,win32gui,win32process,ctypes
    from freefall.act.windows import WindowsBackend
    window=win32gui.GetForegroundWindow()
    if not window:return None
    pid=win32process.GetWindowThreadProcessId(window)[1]
    try:
        proc=win32api.OpenProcess(0x1000,False,pid)
        try:
            buf=ctypes.create_unicode_buffer(32768)
            n=ctypes.c_uint(len(buf))
            if not ctypes.windll.kernel32.QueryFullProcessImageNameW(ctypes.c_void_p(int(proc)),0,buf,ctypes.byref(n)):return None
            exe=os.path.basename(buf.value)
        finally:proc.Close()
    except OSError:return None
    keys=shortcut(words,exe)
    if not keys:return None
    backend=WindowsBackend()
    events=plan_events(parse_line('press '+'+'.join(keys)),None,HeldState())
    if any(win32api.GetAsyncKeyState(v)&0x8000 for v in (16,17,18,91,92)):return 'Release the modifier keys and try again.'
    pressed=[]
    try:
        for event in events:
            if stop.is_set() or win32gui.GetForegroundWindow()!=window:return 'Stopped because the target changed or the action was cancelled.'
            backend.post(event)
            if event.kind=='key_down':pressed.append(event.key)
            elif event.kind=='key_up':pressed.remove(event.key)
    finally:
        for event in events:
            if event.kind=='key_up' and event.key in pressed:backend.post(event)
    return 'Sent '+'+'.join(keys)+' to '+exe[:-4]+'.'
