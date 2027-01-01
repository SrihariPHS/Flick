"""Things they taught Flick to do. It does one when they ask for it by name, never by itself.

What was learned is a way that worked, not a permission. Doing it goes through the ordinary lane and tools, so anything
that sends, deletes or pays is asked about each time.
"""
import json, os, re, uuid
import kit
from kit import tool, Done, Refused

MOST=100
def Locked():return kit.Locked('taught')
def path():return kit.data('taught.json')
def everything():
    try:
        with open(path(),encoding='utf-8') as f:return [r for r in json.load(f) if isinstance(r,dict) and r.get('id') and r.get('name')]
    except OSError:return []
    except (ValueError,TypeError):
        # Damaged. Keep it to one side, so the next save doesn't wipe out what could still be read.
        os.replace(path(),path()+'.damaged');return []
def store(rows):kit.write(path(),json.dumps(rows,ensure_ascii=False,indent=1))
def forget_(ident):
    with Locked():store([r for r in everything() if r['id']!=ident])

def checked(steps):
    out=[]
    for s in steps:
        if not isinstance(s,dict) or not s.get('tool'):raise Refused('Each step needs a tool and its args.')
        name=s['tool'];entry=kit.TOOLS.get(name)
        if not entry or not entry.about:raise Refused(f'There is no tool called {name}.')
        if name.startswith(('taught.','undo','help.','me.')):raise Refused(f'{name} can’t be part of something you teach.')
        out.append(dict(tool=name,args=kit.arguments(name,dict(s.get('args') or {}))))
    return out
def find(name):
    want=str(name).casefold().split();rows=everything()
    exact=[r for r in rows if r['name'].casefold()==' '.join(want)]
    rows=exact or [r for r in rows if want and all(w in r['name'].casefold() for w in want)]
    if not rows:raise Refused('They have not taught you that. '+(line() or 'They have taught you nothing yet.'))
    if len(rows)>1:raise Refused('More than one fits: '+', '.join(r['name'] for r in rows)+'.')
    return rows[0]
def line():
    """What every request may need to know: only the names."""
    names=[r['name'] for r in everything()]
    return 'They taught you to do these when asked (taught.use): '+'; '.join(names[-30:])+'.' if names else ''

# “Every Friday” and “at 8 tonight”. Flick has no clock of its own, and must not say that it has.
LATER=re.compile(r"(?i)\bremind me\b|\bin (?:\d+|an?|half an?|a few|two|five|ten) (?:min(?:ute)?s?|hours?|days?)\b|\b(?:every|each) (?:\d+\s+)?(?:day|days|week|weeks|month|months|hour|hours|morning|afternoon|evening|night|weekday|weekdays|weekend|weekends|(?:mon|tues|wednes|thurs|fri|satur|sun)day)s?\b|\b(?:daily|weekly|monthly|hourly)\b|\bwhen(?:ever)? (?:a|an|any) new\b|\bon a schedule\b")
def later(words):
    if 'later.add' in kit.TOOLS:return 'For a reminder, or something to do at a set time or again and again, use later.add, once for each. Flick then starts it by itself while it is open and the Mac is awake.' if LATER.search(words or '') else ''
    return ('Flick does nothing by itself at a later time. Never say it will. For a reminder or something at a set time, put it in their Reminders or Calendar app if they want that. '
            'For work they repeat, do it now if they asked for it now, or keep the way with taught.save, and say they can ask for it by name.') if LATER.search(words or '') else ''

# What someone says when they want it learned. A helper that writes lessons nobody asked for fills their list with rubbish.
WANTED=re.compile(r"(?i)\b(?:learn(?:ed|t|ing)?|teach(?:ing)?|taught|memori[sz]e|routines?|shortcuts?|from now on|next time|in (?:the )?future|always|whenever|every ?(?:day|time|week|month|morning|night)|each (?:day|time|week|month)|daily|weekly|monthly|when(?:ever)? i (?:say|ask|tell)|show(?:ed|n|ing)? you|that['’]?s (?:how|the way)|(?:the|this|that) way)\b|\bremember (?:how|this|that|to|it|what)\b|\bsave (?:it|this|that|these|the steps) as\b|\bthey just showed you\b")
@tool('taught.save','keep how to do something, so they can ask for it by name later. Only when they want Flick to learn a way of doing it. Saving a page, an item or a message for later is done with that page’s own wish list, bookmark or save button. Either steps: [{"tool","args"}] from these tools, or request: the way to do it, in words',effect=kit.CHANGE,says='Learning that')
def save(job,name,steps=(),request=''):
    if job.private:raise Refused('Private mode is on, so nothing is saved.')
    if job.words and job.words.isascii() and not WANTED.search(job.words) and not LATER.search(job.words):raise Refused('They did not ask you to learn anything, so nothing was kept. Just do what they asked.')
    name=' '.join(name.split())[:60];steps=checked(steps);request=' '.join(request.split())[:2000]
    if not name:raise Refused('Give it a short name.')
    if bool(steps)==bool(request):raise Refused('Give either steps or request.')
    row=dict(id=uuid.uuid4().hex,name=name,about=request or ', then '.join(kit.TOOLS[s['tool']].line(s['args']) for s in steps)+'.',steps=steps,request=request)
    with Locked():
        rows=everything();old=any(r['name'].casefold()==name.casefold() for r in rows);rows=[r for r in rows if r['name'].casefold()!=name.casefold()]
        if len(rows)>=MOST:raise Refused('That is as much as Flick can keep. Forget something in Settings, Memory first.')
        store(rows+[row])
    return Done(f'{"Learned the new way to do" if old else "Learned"} “{name}”. '+('Flick can’t start it by itself at a set time, so ask for it by that name.' if LATER.search(job.words or '') and 'later.add' not in kit.TOOLS else 'Ask for it by that name any time.')+' You can see it or forget it in Settings, Memory.')
@tool('taught.use','do something they taught you, by its name',says='Remembering how you do it')
def use(job,name):
    r=find(name)
    if r['steps']:return f'How they do “{r["name"]}”: use these tools now, in this order, with these args: '+json.dumps(r['steps'],ensure_ascii=False)
    return f'How they do “{r["name"]}”. Carry it out now, and ask before anything you would normally ask about: '+r['request']
@tool('taught.forget','forget something they taught you',effect=kit.CHANGE,says='Forgetting that')
def forget(job,name):
    r=find(name);forget_(r['id']);return Done(f'Forgot “{r["name"]}”.')

def main(args):
    """For Settings: list, or forget and an id."""
    if args[:1]==['forget']:forget_(args[1])
    return dict(taught=[dict(id=r['id'],name=r['name'],about=r['about']) for r in reversed(everything())])
