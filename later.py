"""Reminders, and jobs that start by themselves at a time or again and again. The app keeps the list and the clock (Later.swift);
this reads what was meant. A job is carried out as an ordinary request, so anything that can't be undone is still asked about.
"""
import calendar, re, time
from datetime import datetime, timedelta
import kit
import person
from kit import tool, Done, Refused

DAYS=['mon','tue','wed','thu','fri','sat','sun']
FIRED='It is time for something they asked for earlier' # how a started job begins, so it never plans itself again
def rule(every):
    """How often, as the app keeps it: dict(days=[0..6]), dict(seconds=n), dict(monthly=True), or {} for once."""
    said=' '.join(str(every or '').lower().split())
    if said in ('','once','no','none','never'):return {}
    if re.fullmatch(r'(?:every ?)?(?:day|daily|days|morning|afternoon|evening|night)s?',said):return dict(days=list(range(7)))
    if re.fullmatch(r'(?:every ?|once a ?)?(?:week|weekly)',said):return dict(weekly=True) # on the day it starts
    if re.fullmatch(r'(?:every )?(?:month|months|monthly)',said):return dict(monthly=True)
    m=re.fullmatch(r'(?:every )?(\d+)? ?(m|mins?|minutes?|h|hrs?|hours?)',said)
    if m:
        n=int(m[1] or 1)*(3600 if m[2][0]=='h' else 60)
        if n<300:raise Refused('Every five minutes is as often as it goes.')
        return dict(seconds=n)
    days=set()
    for w in re.findall(r'[a-z]+',said):
        if w in ('every','and','on','each'):continue
        if w.startswith('weekday'):days|=set(range(5))
        elif w.startswith('weekend'):days|={5,6}
        elif len(w)>2 and w[:3] in DAYS:days.add(DAYS.index(w[:3]))
        else:raise Refused('every is one of: day, weekdays, weekends, month, days such as "mon,thu", or a time such as "2 hours".')
    return dict(days=sorted(days)) if days else {}
def first(at,how,now):
    """When it happens first, as a datetime."""
    text=str(at).strip().replace('T',' ')
    for form in ('%Y-%m-%d %H:%M','%Y-%m-%d %H:%M:%S'):
        try:when=datetime.strptime(text,form);break
        except ValueError:when=None
    if not when:raise Refused('at is the date and time as 2027-01-16 09:00, worked out from the time now.')
    if when>now+timedelta(days=800):raise Refused('That is too far ahead to keep.')
    if how.pop('weekly',None):how['days']=[when.weekday()]
    if how.get('monthly'):how['monthday']=when.day # the 31st stays the 31st after a short month
    if how.get('days'):
        while when<=now or when.weekday() not in how['days']:when+=timedelta(days=1)
    elif how.get('seconds'):
        while when<=now:when+=timedelta(seconds=how['seconds'])
    elif when<=now-timedelta(minutes=1):
        if not how:raise Refused('That time has already gone. Take the next one they can mean, or ask.')
        while when<=now:
            y,m=when.year+when.month//12,when.month%12+1
            when=when.replace(year=y,month=m,day=min(how['monthday'],calendar.monthrange(y,m)[1]))
    return when
def spoken(when,how,now):
    clock=(when.strftime('%I:%M').lstrip('0').removesuffix(':00'))+when.strftime(' %p').lower()
    if how.get('seconds'):
        n=how['seconds'];return 'every '+('hour' if n==3600 else f'{n//3600} hours' if n%3600==0 else f'{n//60} minutes')+f', from {clock}'
    if how.get('monthly'):return f'on day {how.get("monthday",when.day)} of every month at {clock}'
    if how.get('days'):
        d=how['days'];return ('every day' if len(d)==7 else 'every weekday' if d==[0,1,2,3,4] else 'every weekend day' if d==[5,6] else 'every '+' and '.join(['Monday','Tuesday','Wednesday','Thursday','Friday','Saturday','Sunday'][x] for x in d))+f' at {clock}'
    away=(when.date()-now.date()).days
    return f'{"today" if away==0 else "tomorrow" if away==1 else when.strftime("%A")+" "+str(when.day)+when.strftime(" %B")} at {clock}'

@tool('later.add','remind them, or do something by yourself, at a set time or again and again. Not when they name the app it goes in, such as Reminders or Calendar: use that app. Never make up a time: ask. do: the job as they would ask for it then, or "" for only a reminder. say: a few words that name it. at: first date and time, as 2027-01-16 09:00. every: "" for once, day, weekdays, weekends, month, "mon,thu" or "2 hours"',effect=kit.CHANGE,says='Setting that up')
def add(job,say,at,do='',every=''):
    if job.private:raise Refused('Private mode is on, so nothing is saved.')
    if (job.words or '').startswith(FIRED):raise Refused('This job was started by the clock and is planned already. Just do it.')
    now=datetime.now();how=rule(every);when=first(at,how,now);say=' '.join(say.split())[:120]
    words=person.mask(' '.join((job.words or '').split())[:600])
    action=person.mask(' '.join(do.split())[:1500])
    got=job.app('later',op='add',say=say,job=action,words=words,at=when.timestamp(),**how)
    if not got.get('ok'):raise Refused(got.get('said') or 'Flick couldn’t set that up.')
    return Done(('I’ll do it ' if do.strip() else 'I’ll remind you ')+spoken(when,how,now)+f': {say}.')
@tool('later.list','what is planned for later: reminders and jobs that start by themselves')
def listed(job):
    got=job.app('later',op='list')
    return got.get('said') or 'Nothing is planned.'
@tool('later.remove','take a reminder or planned job off the list. which: words from its name',effect=kit.CHANGE,says='Taking that off the list')
def remove(job,which):
    got=job.app('later',op='remove',which=which)
    if not got.get('ok'):raise Refused(got.get('said') or 'There is nothing like that planned.')
    return Done(got.get('said') or 'Taken off the list.')
