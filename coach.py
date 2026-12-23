"""Walking someone through it: one thing to do at a time, shown where it is, while they do it themselves.

The model writes the steps it is sure of. From there Flick points at the first one and waits. It looks again only when
the person clicks or types, so waiting costs nothing, and it decides here whether that was the step. The model is asked
again only when its steps run out or the screen went somewhere they don't lead.
"""
import re, time

FIELD=re.compile(r'(?:TextField|TextArea|SearchField|ComboBox|SecureTextField)$')
ROW=re.compile(r'^\s*(e\d+) (\w+)(?:\[[^\]]*\])?[^"=]*(?:"([^"]*)")?(?: = "(.*)")?')
AIM=re.compile(r'^(?:e\d+|#\d+)$')
def flat(text):return ' '.join(re.sub(r'[\W_]+',' ',text or '').casefold().split())
def rows(view):
    out={}
    for line in view.splitlines():
        m=ROW.match(line)
        if m:out[m[1]]=(re.sub('^AX','',m[2]),m[3] or '',m[4] or '')
    return out
def surface(view):
    """What the screen says, whatever numbers its controls have today. Clocks and counters don't count as a change."""
    return re.sub(r'\d+','#',re.sub(r'(?m)^\s*e\d+ ','',"\n".join(l for l in view.splitlines() if not l.startswith('# change') and '(off-screen)' not in l)))
def front(view):
    m=re.search(r'(?m)^# window "([^"]*)"',view);return m[1] if m else ''
def named(view,name):
    """The one control with this name. Two that fit is no answer: pointing at the wrong one is worse than asking."""
    found=[(i,r) for i,r in rows(view).items() if r[1] and flat(r[1])==flat(name) and '(off-screen)' not in r[1]]
    usable=[x for x in found if x[1][0] not in ('StaticText','Text','Heading','Image')] or found
    return usable[0][0] if len(usable)==1 else None

class Coach:
    """`read()` gives the app as text, `where(id=…)` or `where(menu=…)` a box and how deep an open menu goes,
    `show(…)` puts it on screen."""
    SOON=1.6      # how long a menu, sheet or page may take to bring up the next thing
    PATIENCE=900  # nobody has touched anything for this long
    def __init__(self,steps,view,read,where,show,sleep=time.sleep,clock=time.monotonic,before=0):
        self.before=before      # steps they already did, when the model was asked for more along the way
        self.steps=list(steps);self.read,self.where,self.show,self.sleep,self.clock=read,where,show,sleep,clock
        self.view=view;self.done=[];self.at=0;self.slips=0;self.now=None;self.next_look=0;self.since=clock()
    # Each of these returns None while the person has something to do, or a note for the model.
    def begin(self):return self.point()
    def point(self):
        """Find the next thing and show it. It may still be on its way."""
        if self.at>=len(self.steps):return 'They did every step you gave. Look at this read. If what they wanted is there, use done. If more is needed, guide them on from here.'
        on,text=self.steps[self.at];end=self.clock()+self.SOON
        while True:
            if self.aim(on,text):self.since=self.clock();self.slips=0;return None
            if self.clock()>=end:break
            self.sleep(.2);self.view=self.read() or self.view
        return f'Flick could not find “{on}” for the next step ({text}). Look at this read and guide them on from here.'
    def aim(self,on,text):
        if '>' in on:
            spot=self.where(menu=on)
            if not spot:return False
            box,depth,of=spot
            self.now=dict(on=on,text=text,kind='menu',deep=depth,last=depth==of-1,view=self.view)
            part=[p.strip() for p in on.split('>')][depth]
            # The words are about the last part. On the way there, only say what to open.
            self.display(box,text if depth==of-1 else f'Click {part}')
            self.next_look=self.clock()+.5 if depth else 0
            return True
        key=on if AIM.match(on) and on in rows(self.view) else named(self.view,on)
        spot=self.where(id=key) if key else None
        if not spot:return False
        role,label,value=rows(self.view)[key]
        self.now=dict(on=key,text=text,kind='type' if FIELD.search(role) else 'click',role=role,label=label,value=value,view=self.view)
        self.next_look=0;self.display(spot[0],text);return True
    def display(self,box,text):
        # A choice in a menu that a button opened is a click, but the outline still has to lie over that open menu.
        self.show(box=box,text=text,step=self.before+len(self.done)+1,kind='menu' if self.now.get('role','').startswith('Menu') and self.now['role']!='MenuButton' else self.now['kind'])
    def finish(self,did):
        self.done.append(did);self.at+=1;self.next_look=0
        return self.point()
    def ahead(self):
        """The step after this one is on screen now and was not before: they got there, whichever way they went."""
        if self.at+1>=len(self.steps):return False
        on=self.steps[self.at+1][0]
        return '>' not in on and not AIM.match(on) and named(self.view,on) and not named(self.now['view'],on)
    def target(self):
        """The control as it is now, by what it is called, since the numbers can change."""
        now=self.now;same=[r for r in rows(self.view).values() if r[0]==now['role'] and r[1]==now['label']]
        return same[0] if len(same)==1 else rows(self.view).get(now['on'])
    def touched(self,inside=False,typed=False,enter=False):
        """They clicked or typed. Was that it?"""
        now=self.now;self.since=self.clock()
        if not now:return None
        if now['kind']=='menu':return self.menu(inside)
        self.sleep(.15);before=self.view;self.view=self.read() or self.view
        if now['kind']=='type':
            left=self.target()
            entered=left and left[2]!=now['value'] and left[2].strip()
            # A password never shows, so its own Return, or moving on, is all there is to go by.
            hidden=now['role']=='SecureTextField'
            if (typed or enter) and entered or enter and hidden or self.ahead():return self.finish('typed in '+(now['label'] or 'the field'))
            if inside or typed:return None
        elif inside:return self.finish('clicked '+(now['label'] or 'it'))
        else:
            left=self.target()
            if self.ahead() or left and left[2]!=now['value'] and now['role'] in ('CheckBox','RadioButton','Switch','PopUpButton','Slider'):return self.finish('did it another way')
        if surface(self.view)==surface(before):return self.slip() if not typed else None
        # Something else opened, or the thing to click is gone.
        if front(self.view)!=front(now['view']) or not self.target():
            return 'They did something else and the screen changed. Tell them kindly in the next guide step how to get back or on from here. Don’t blame them. The step they were on: '+now['text']
        return self.slip()
    def slip(self):
        """A click that missed changes nothing, so it only needs a nudge, and only after the second one."""
        self.slips+=1
        if self.slips==2:self.show(hint='It’s the outlined one.')
        return None
    def menu(self,inside):
        now=self.now
        if inside and now['last']:self.sleep(.25);self.view=self.read() or self.view;return self.finish('chose '+now['on'])
        self.sleep(.12)
        spot=self.where(menu=now['on'])
        if not spot:self.view=self.read() or self.view;return 'That menu is not there now. Look at this read and guide them on from here.'
        if spot[1]!=now['deep']:self.aim(now['on'],now['text'])
        elif not inside:return self.slip()
        return None
    def tick(self):
        """A submenu opens under a resting pointer, without a click."""
        if self.now and self.now['kind']=='menu' and self.next_look and self.clock()>=self.next_look:
            self.next_look=self.clock()+.5
            spot=self.where(menu=self.now['on'])
            if spot and spot[1]!=self.now['deep']:self.aim(self.now['on'],self.now['text'])
        return None
    def left(self):return self.clock()-self.since>self.PATIENCE
    def story(self):
        """Where they are, for the model, when they say something half way."""
        return ('You were guiding them. '+('They already: '+'; '.join(self.done)+'. ' if self.done else '')+'The step on screen: '+(self.now or {}).get('text','')+'. '
                'If they only asked about it, guide the same step again with the answer in its text. If they want you to do it, carry out everything that is left yourself. If they are stuck, guide a smaller step.')
