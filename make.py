"""Little apps made to order: a tip calculator, a chore chart, a quiz. One page, written by a model beside the lane, shown by
the app in a window of its own (Make.swift). It is sealed: no internet, no files, nothing of the person's but what they type in it.
"""
import json, os, re
import kit, web
from kit import tool, Done, Refused

MOST=600_000
WRITER='''You write one small app as a single HTML page, for a person who asked for it in their own words. They see it in a window of 420 by 620 points that they can resize.
Make what they asked for complete and correct, with sensible starting values, so it is useful the moment it opens. No extra features, no instructions, no welcome text.
Plain HTML, CSS and JavaScript in the one page. No links, no outside files, fonts, images or requests: there is no internet. Draw with CSS, SVG or canvas. Keep what they enter in localStorage when it is theirs to keep, such as a list or scores, and read it back in a try block.
Look: like a calm Apple app. font: -apple-system, system-ui, sans-serif. color-scheme: light dark, with system colours or good colours for both. One accent colour. Roomy, big targets of 44 points, large clear numbers with tabular-nums, round corners, nothing that scrolls sideways at 320 points. A visible label on every field, keys work, focus shows, and movement stops for prefers-reduced-motion.
Never use alert, confirm or prompt. Money and shares are rounded to cents only when shown, and people never get a NaN: empty or odd input gives an empty result.'''
SHAPE=dict(type='object',additionalProperties=False,required=['name','html'],properties=dict(name=dict(type='string',description='two or three words'),html=dict(type='string',description='the whole page, from <!doctype html>')))
def folder():return kit.data('made','x')[:-1]
def known():
    try:return sorted(f[:-5] for f in os.listdir(folder()) if f.endswith('.html'))
    except OSError:return []
def show(job,name):
    got=job.app('made',name=name,path=os.path.join(folder(),name+'.html'))
    if not got.get('ok'):raise Refused(got.get('said') or 'The window did not open.')
def checked(found):
    html=str(found.get('html') or '');name=' '.join(re.sub(r'[^\w &+-]',' ',str(found.get('name') or '')).split())[:40]
    if not name or not re.search(r'(?i)<(?:body|main|div|canvas|svg|form|script)\b',html) or len(html)>MOST:raise Refused('What came back was not an app. Nothing was made.')
    return name,html

@tool('make.app','make a small app of their own and open it: a calculator, timer, quiz, chart, list, game. what: everything they said they want in it. change: the name of one made before, to change that one',effect=kit.CHANGE,says='Making it')
def app(job,what,change=''):
    before=''
    if change:
        name=pick(change)
        with open(os.path.join(folder(),name+'.html'),encoding='utf-8') as f:before=f'\n\nChange the app below, called {name}. Keep all the rest of it and its localStorage names as they are.\n{f.read()}'
    found,_=web.ask(job,WRITER,SHAPE,'They want: '+what[:2000]+before,tools='',limit=150)
    made,html=checked(found);name=name if change else made
    if not change:
        taken={k.casefold() for k in known()};plain=name;n=2
        while name.casefold() in taken:name=f'{plain} {n}';n+=1
    kit.write(os.path.join(folder(),name+'.html'),html);job.check();show(job,name)
    return Done(f'{"Changed" if change else "Made"} {name}. Say “open {name}” to get it back any time.')
def pick(which):
    want=str(which).casefold().split();rows=[k for k in known() if want and all(w in k.casefold() for w in want)]
    exact=[k for k in rows if k.casefold()==' '.join(want)]
    if len(exact or rows)!=1:raise Refused(('More than one fits: '+', '.join(rows) if rows else 'There is no such app. Made so far: '+(', '.join(known()) or 'none'))+'.')
    return (exact or rows)[0]
@tool('make.open','open a small app Flick made for them before, by its name',says='Opening it')
def reopen(job,name):
    name=pick(name);show(job,name);return Done(f'Opened {name}.',aside=False)
def line():return 'Small apps made for them before (make.open): '+', '.join(known()[-20:])+'.' if known() else ''
