"""Switches of this Mac that people ask for in a word: dark mode, volume, sound, brightness and Wi-Fi. Mend knows how to
read and set them. Doing it here takes a moment, where Settings takes a dozen presses.
"""
import re
import kit
if not kit.WINDOWS:import mend
from kit import tool, Done, Refused

NAMES={'dark mode':'Dark mode','volume':'Volume','sound':'Sound','brightness':'Brightness','wifi':'Wi-Fi'}
ALIAS={'dark':'dark mode','dark theme':'dark mode','appearance':'dark mode','light mode':'light','night mode':'dark mode','mute':'mute','audio':'sound','wi-fi':'wifi','wireless':'wifi','screen brightness':'brightness'}
LEVELS=('volume','brightness')
WINDOWS=kit.WINDOWS
NAME='pc.set' if WINDOWS else 'mac.set'
def now(mac,what):
    """How it is set: True or False, or 0 to 100. None when this Mac doesn't say."""
    mac.forget()
    if what=='volume':v=mend._volume(mac);return None if v is None else round(v*100)
    if what=='sound':m=mend._muted(mac);return None if m is None else not m
    if what=='wifi':
        port=mend.wifi_port(mac);said=mac.text('networksetup','-getairportpower',port) if port else ''
        return True if ': On' in said else False if ': Off' in said else None
    got=mac.tool({'dark mode':'dark'}.get(what,what),'get').get('is')
    return got
def put(mac,what,value):
    if what=='volume':return mac.tool('volume',str(value)).get('ok')
    if what=='sound':return mac.tool('mute','off' if value else 'on').get('ok')
    if what=='wifi':return mac.run('networksetup','-setairportpower',mend.wifi_port(mac),'on' if value else 'off')[0]==0
    return mac.tool({'dark mode':'dark'}.get(what,what),str(value) if what in LEVELS else 'on' if value else 'off').get('ok')
def meant(what,value,was):
    """The value they asked for, from "on", "up", "50", "+10" and the like."""
    said=str(value).strip().casefold().rstrip('%').strip()
    if said in ('toggle','switch','flip') and what not in LEVELS:return not was
    if what in LEVELS:
        step=re.fullmatch(r'([+-])\s*(\d{1,3})',said)
        if step:return max(0,min(100,(was or 0)+int(step[1]+step[2])))
        if said in ('up','louder','higher','brighter','more'):return min(100,(was or 0)+15)
        if said in ('down','quieter','lower','dimmer','less'):return max(0,(was or 0)-15)
        if said in ('max','full','maximum'):return 100
        if said in ('min','minimum','off'):return 0
        if re.fullmatch(r'\d{1,3}(?:\.\d+)?',said) and float(said)<=100:return round(float(said))
        raise Refused(f'{what} is 0 to 100, up or down.')
    if said in ('on','true','yes','1','dark'):return True
    if said in ('off','false','no','0','light'):return False
    raise Refused(f'{what} is on or off.')
def told(what,value):return f'{NAMES[what]} is '+(f'at {value}%' if what in LEVELS else 'on' if value else 'off')+'.'

@tool(NAME,'change a switch of this computer at once, instead of going through Settings. what: dark mode|volume|sound|brightness'+('' if WINDOWS else '|wifi')+'. value: on, off, 0 to 100, up or down. sound off is mute. Only for a change they asked for: something that does not work is found with mend.check first',effect=kit.CHANGE,says=lambda a:'Changing '+NAMES.get(str(a.get('what','')).lower(),'that').lower())
def change(job,what,value):
    what=' '.join(str(what).lower().split());what=ALIAS.get(what,what)
    if what=='mute':what,value='sound','off' if str(value).lower() in ('on','true','yes','1') else 'on'
    if what=='light':what,value='dark mode','off' if str(value).lower() in ('on','true','yes','1') else 'on'
    if what not in NAMES:raise Refused('what is one of: '+', '.join(NAMES)+'. For anything else use the ordinary controls.')
    if WINDOWS:
        import winswitches as here
        mac=None;read,write,muted=here.now,here.put,lambda:here.now('sound') is False
    else:
        mac=mend.Mac();read,write,muted=(lambda w:now(mac,w)),(lambda w,v:put(mac,w,v)),(lambda:mend._muted(mac))
    was=read(what)
    if was is None:raise Refused(f'This computer does not let Flick change {what} directly. Use its own Settings page.')
    new=meant(what,value,was)
    if what=='volume' and new and muted():write('sound',True)
    if new==was:return Done(told(what,was))
    if not job.private:job.undo(told(what,new).rstrip('.'),NAME,dict(what=what,value=str(was) if what in LEVELS else 'on' if was else 'off'))
    write(what,new)
    import time
    for _ in range(12):
        got=read(what)
        if got==new or what in LEVELS and got is not None and abs(got-new)<=4:return Done(told(what,new))
        time.sleep(.1)
    raise Refused(f'{NAMES[what]} did not change. Use its own Settings page.')
