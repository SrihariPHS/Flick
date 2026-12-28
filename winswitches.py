"""The switches of a Windows PC, for switches.py: dark mode, volume, sound and brightness, each read and set where Windows
keeps it. None means this PC doesn't say, and the person's own Settings are used instead.
"""
import ctypes, subprocess, uuid

THEME=r'Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
def _dark(value=None):
    import winreg
    with winreg.OpenKey(winreg.HKEY_CURRENT_USER,THEME,0,winreg.KEY_READ|winreg.KEY_WRITE) as key:
        if value is None:
            try:return winreg.QueryValueEx(key,'AppsUseLightTheme')[0]==0
            except FileNotFoundError:return False
        for name in ('AppsUseLightTheme','SystemUsesLightTheme'):winreg.SetValueEx(key,name,0,winreg.REG_DWORD,0 if value else 1)
    # Open windows and the taskbar only change when they are told.
    done=ctypes.c_size_t()
    ctypes.windll.user32.SendMessageTimeoutW(0xFFFF,0x001A,0,'ImmersiveColorSet',0x0002,200,ctypes.byref(done))
    return True

def _guid(text):return (ctypes.c_byte*16).from_buffer_copy(uuid.UUID(text).bytes_le)
def _call(thing,place,*kinds):
    table=ctypes.cast(thing,ctypes.POINTER(ctypes.POINTER(ctypes.c_void_p))).contents
    return ctypes.WINFUNCTYPE(ctypes.c_long,ctypes.c_void_p,*kinds)(table[place])
def _speaker(do):
    """Runs do with the volume control of the speakers in use."""
    ole=ctypes.windll.ole32;started=ole.CoInitialize(None)>=0;held=[]
    try:
        devices,device,volume=ctypes.c_void_p(),ctypes.c_void_p(),ctypes.c_void_p()
        if ole.CoCreateInstance(_guid('bcde0395-e52f-467c-8e3d-c4579291692e'),None,23,_guid('a95664d2-9614-4f35-a746-de8db63617e6'),ctypes.byref(devices)):return None
        held.append(devices)
        if _call(devices,4,ctypes.c_int,ctypes.c_int,ctypes.c_void_p)(devices,0,1,ctypes.byref(device)):return None
        held.append(device)
        if _call(device,3,ctypes.c_void_p,ctypes.c_ulong,ctypes.c_void_p,ctypes.c_void_p)(device,_guid('5cdf2c82-841e-4546-9722-0cf74078229a'),23,None,ctypes.byref(volume)):return None
        held.append(volume);return do(volume)
    finally:
        for thing in reversed(held):_call(thing,2)(thing)
        if started:ole.CoUninitialize()
def _volume(value=None):
    def do(v):
        if value is None:
            level=ctypes.c_float()
            return None if _call(v,9,ctypes.c_void_p)(v,ctypes.byref(level)) else round(level.value*100)
        return not _call(v,7,ctypes.c_float,ctypes.c_void_p)(v,value/100,None)
    return _speaker(do)
def _sound(value=None):
    def do(v):
        if value is None:
            muted=ctypes.c_int()
            return None if _call(v,15,ctypes.c_void_p)(v,ctypes.byref(muted)) else not muted.value
        return _call(v,14,ctypes.c_int,ctypes.c_void_p)(v,0 if value else 1,None)>=0
    return _speaker(do)

def _shell(script):
    try:return subprocess.run(['powershell','-NoProfile','-NonInteractive','-Command',script],capture_output=True,text=True,timeout=8,creationflags=subprocess.CREATE_NO_WINDOW).stdout.strip()
    except (OSError,subprocess.SubprocessError):return ''
def _brightness(value=None):
    # Only screens built into the machine answer this.
    if value is None:
        said=_shell('(Get-CimInstance -Namespace root/WMI -ClassName WmiMonitorBrightness -ErrorAction Stop).CurrentBrightness')
        return int(said.split()[0]) if said[:1].isdigit() else None
    return _shell('Get-CimInstance -Namespace root/WMI -ClassName WmiMonitorBrightnessMethods | Invoke-CimMethod -MethodName WmiSetBrightness -Arguments @{Timeout=0;Brightness=%d} | Out-Null; "ok"'%int(value))=='ok'

SWITCHES={'dark mode':_dark,'volume':_volume,'sound':_sound,'brightness':_brightness}
def now(what):return SWITCHES[what]() if what in SWITCHES else None
def put(what,value):return SWITCHES[what](value)
