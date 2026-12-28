"""Little apps made to order: a tip calculator, a chore chart, a quiz. One page, written by a model beside the lane, shown by
the app in a window of its own (Make.swift). It is sealed: no internet, no files, nothing of the person's but what they type in it.
"""
import json, os, re
import kit, web
from kit import tool, Done, Refused

MOST=600_000
# The look is ready-made, so only what makes this app different has to be written. That is most of the wait.
LOOK='''<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width"><title></title><style>
:root{color-scheme:light dark;--accent:light-dark(#0a66d8,#4da3ff);--on:light-dark(#fff,#04121f);--bg:light-dark(#f5f5f7,#1c1c1e);--card:light-dark(#fff,#2c2c2e);--line:light-dark(#d8d8dd,#48484a);--soft:light-dark(#5f5f66,#aeaeb4);--good:light-dark(#1b7f3b,#4cd471);--bad:light-dark(#c0271a,#ff7b70)}
*{box-sizing:border-box}html{font:16px/1.4 -apple-system,system-ui,sans-serif;background:var(--bg)}body{margin:0 auto;padding:20px;max-width:640px;display:grid;gap:14px;align-content:start;font-variant-numeric:tabular-nums}
main,form,fieldset,section:not(.card){display:grid;gap:14px;margin:0;padding:0;border:0;min-width:0}h1{font-size:22px;margin:0}h2{font-size:17px;margin:0}p{margin:0}.card{background:var(--card);border-radius:14px;padding:16px;display:grid;gap:12px}.row{display:flex;gap:10px;align-items:center;flex-wrap:wrap}.row>*{flex:1 1 auto;min-width:0}.between{display:flex;justify-content:space-between;align-items:baseline;gap:12px}
label{display:grid;gap:6px;color:var(--soft);font-size:14px}input,select,textarea{font:inherit;font-size:17px;color:CanvasText;background:var(--bg);border:1px solid var(--line);border-radius:10px;padding:10px 12px;min-height:44px;width:100%}input[type=checkbox],input[type=radio]{width:22px;min-height:22px;accent-color:var(--accent);flex:none}input[type=range]{padding:0;accent-color:var(--accent)}
button{font:inherit;font-weight:600;min-height:44px;padding:10px 16px;border-radius:10px;border:1px solid var(--line);background:var(--card);color:CanvasText;cursor:pointer}button.main,button[aria-pressed=true]{background:var(--accent);color:var(--on);border-color:transparent}button:disabled{opacity:.45}:focus-visible{outline:3px solid var(--accent);outline-offset:2px}
.big{font-size:40px;font-weight:700;line-height:1.1}.soft{color:var(--soft);font-size:14px}.good{color:var(--good)}.bad{color:var(--bad)}ul{list-style:none;margin:0;padding:0;display:grid;gap:8px}table{width:100%;border-collapse:collapse}td,th{padding:10px 8px;border-bottom:1px solid var(--line);text-align:left}svg,canvas{max-width:100%}
@media(prefers-reduced-motion:reduce){*{animation:none!important;transition:none!important}}
</style></head><body>
'''
WRITER='''You write one small app for a person who asked for it in their own words. They see it in a window of 420 by 620 points that they can resize. You write only what goes inside <body>, then one <script>. The page around it and its style are there already.
Make what they asked for complete and correct, with sensible starting values, so it is useful the moment it opens. No extra features, no instructions, no welcome text. They are waiting, so write it short: plain compact HTML and JavaScript, no comments.
Ready to use, so add no <style> unless this app needs something of its own, such as a board or a chart: h1, h2, .card (a panel), .row (side by side), .between (words left, number right), .big (the number that matters), .soft .good .bad (text colours), label around each input, button and button.main, button[aria-pressed], ul, table. Colours: var(--accent), --on, --bg, --card, --line, --soft, --good, --bad. All of it works in light and dark.
No links, outside files, fonts, images or requests: there is no internet. Draw with CSS, SVG or canvas. Keep what they enter in localStorage when it is theirs to keep, such as a list or scores, and read it back in a try block.
A visible label on every field, and keys work. Never use alert, confirm or prompt. Money and shares are rounded to cents only when shown, and people never get a NaN: empty or odd input gives an empty result.'''
SHAPE=dict(type='object',additionalProperties=False,required=['name','html'],properties=dict(name=dict(type='string',description='two or three words'),html=dict(type='string',description='what goes inside <body>, then one <script>')))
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
    if re.search(r'(?i)<!doctype|<html\b',html[:300]):return name,html # it wrote a whole page after all
    return name,LOOK.replace('<title></title>',f'<title>{name}</title>')+html+'\n</body></html>'

@tool('make.app','make a small app of their own and open it: a calculator, timer, quiz, chart, list, game. what: everything they said they want in it. change: the name of one made before, to change that one',effect=kit.CHANGE,says='Making it')
def app(job,what,change=''):
    before=''
    if change:
        name=pick(change)
        with open(os.path.join(folder(),name+'.html'),encoding='utf-8') as f:old=f.read()
        old=old.partition('</head><body>\n')[2].removesuffix('\n</body></html>') or old
        before=f'\n\nChange the app below, called {name}. Keep all the rest of it and its localStorage names as they are.\n{old}'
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
