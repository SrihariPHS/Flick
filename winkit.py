"""Flick's own abilities on Windows: files, papers, saved details, what they taught it, and guiding them through things.

The app starts this once and keeps it. Both sides write one JSON object a line. The app sends `{id, do, ...}`, and gets
`{id, tell}` while something runs and `{id, reply}` once. `{ask}` is this side asking the app for what only it can do, such as
showing the private card or reading a window, and `{answer, ...}` comes back. `{kept}` is what the app has to know to keep saved details from a model.
"""
import json, os, re, sys, threading
import kit
from kit import Refused

# Repairs and what to remember are the Windows app's own. screen.tell needs a lookout it does not have yet.
MINE=('files','papers','person','taught','coach','watch','web','later','make','weather','switches','video')
NOT_HERE=('screen.tell',)
out=threading.Lock()
def send(message):
    with out:sys.stdout.write(json.dumps(message,ensure_ascii=False)+'\n');sys.stdout.flush()

def load():
    import importlib
    for name in MINE:importlib.import_module(name)
    for name in NOT_HERE:kit.TOOLS.pop(name,None)
    return kit.TOOLS
def menu():
    kit.WINDOWS=True # it is written for the Windows app, wherever it is written from
    load();return kit.menu()+'\n'

class App:
    """Questions for the app, each answered on the thread that asked."""
    def __init__(self):self.next=0;self.slots={};self.lock=threading.Lock()
    def ask(self,q,wait=20,stopped=lambda:False,of=0):
        import queue,time
        with self.lock:self.next+=1;ident=self.next;slot=self.slots[ident]=queue.Queue()
        send(dict(ask=dict(q,id=ident,of=of)));end=time.monotonic()+wait
        try:
            while time.monotonic()<end and not stopped():
                try:return slot.get(timeout=.15)
                except queue.Empty:pass
            send(dict(ask=dict(do='over',id=ident,of=of)));return dict(ok=False,said='Flick didn’t answer in time.')
        finally:self.slots.pop(ident,None)
    def answer(self,ident,got):
        slot=self.slots.get(ident)
        if slot:slot.put(got)

# How Windows names things, in the words the guide goes by.
ROLES=dict(Edit='TextField',Document='TextArea',ToggleButton='Switch',ComboBox='ComboBox',Text='StaticText',Hyperlink='Link',ListItem='Row',DataItem='Row',TreeItem='Row',TabItem='Tab',Spinner='TextField')
def read(view):
    """A Windows read with the Mac's names for its parts. A password never shows, so it is told apart by its mark."""
    def one(m):return m[1]+('SecureTextField' if '(password' in m[0] else ROLES.get(m[2],m[2]))+m[3]
    return re.sub(r'(?m)^(\s*e\d+ )(\w+)(.*)$',one,view)

class Host:
    def __init__(self):
        self.app=App();self.running={};self.waiting={};self.coach=None;self.touches=None
    def tell_kept(self):
        """What the app keeps from models and puts in at the last moment. It stays between these two processes of theirs."""
        import person,taught
        try:found=person.details();values={**found,**person.parts(found)};shapes=[[n,p] for n,p,_ in person.patterns()];locked=False
        except Refused:values,shapes,locked={},[],True
        send(dict(kept=dict(values=values,shapes=shapes,locked=locked,line=person.line(),taught=taught.line())))
    def from_app(self,q,of):
        """What a tool asks the app for."""
        q=dict(q);wait=q.pop('wait',6);stopped=q.pop('stopped',lambda:False);got=self.app.ask(q,wait,stopped,of)
        if q['do']=='details':
            import person
            for name,value in (got.pop('values',None) or {}).items():
                if str(value).strip():person.save(name,value)
            self.tell_kept()
        return got
    def job(self,q,stop):
        return kit.Job(lambda line:send(dict(id=q['id'],tell=line)),stop.is_set,q.get('private') is True,str(q.get('words') or ''),lambda asked:self.from_app(asked,q['id']),str(q.get('request') or ''))
    def reply(self,q,reply):
        ident=q['id']
        if reply.ask:
            self.waiting[ident]=reply.ask
            send(dict(id=ident,reply=dict(ask=dict(question=reply.ask.question,lines=[str(l) for l in reply.ask.lines][:6]))));return
        import person
        if reply.changed:self.tell_kept()
        send(dict(id=ident,reply=dict(text=person.mask(reply.text),ok=reply.ok,done=person.mask(reply.done),undoable=reply.undoable,undo=reply.undo_id,changed=reply.changed,aside=reply.aside,over=reply.over,detail=reply.detail,options=reply.options)))
    def handle(self,q,stop):
        do=q.get('do')
        if do=='use':
            name=str(q.get('name') or '')
            if q.get('watching') and kit.TOOLS.get(name) and kit.TOOLS[name].effect!=kit.READ:return self.reply(q,kit.Reply('Observe only is on, so nothing was changed.',ok=False))
            # The search runs on whichever Claude model they use. With another provider there is none to run it.
            if name.startswith('web.'):
                import web;named=str(q.get('model') or '');web.CODEX_MODEL=named if named.startswith('gpt') else '';web.CLAUDE='' if web.CODEX_MODEL else named
            return self.reply(q,kit.call(name,q.get('args'),self.job(q,stop)))
        if do=='go':
            ask=self.waiting.pop(q.get('of'),None);job=self.job(q,stop)
            if not ask:return self.reply(q,kit.Reply('That question is no longer open. Ask again.',ok=False))
            try:reply=kit.settle(ask.go(job),job,True)
            except BaseException as problem:reply=kit.trouble(problem,job)
            return self.reply(q,kit.marked(reply,job))
        if do=='told':
            # “Save my phone number, it's 0412…” is kept without any model hearing it.
            import person
            mine=person.told(str(q.get('words') or ''))
            if not mine:return self.reply(q,kit.Reply('',ok=False))
            # What it was, without what it is: that is all a later turn may know of it.
            got=kit.call('me.save',dict(name=mine[0],value=mine[1]),self.job(q,stop));got.detail=mine[0];return self.reply(q,got)
        if do=='agreed':
            import person;person.OPEN.clear();return send(dict(id=q['id'],reply=dict(ok=True)))
        if do=='desk':
            import desk
            try:got={'ok':True,**desk.main([str(a) for a in q.get('args') or []])}
            except Refused as no:got=dict(ok=False,said=str(no))
            self.tell_kept();return send(dict(id=q['id'],reply=got))
        if do=='steps':
            import watch;return send(dict(id=q['id'],reply=dict(ok=True,text=watch.told(q.get('rows')),steps=watch.steps(q.get('rows')))))
        if do=='guide':return self.guide(q,stop)
        send(dict(id=q['id'],reply=dict(ok=False,text='Unknown request.')))
    def guide(self,q,stop):
        """Shows one step at a time and waits for the person to do it. Ends with a note for the model and a fresh read."""
        import coach,queue
        app=str(q.get('app') or 'front');steps=[(str(s.get('on') or ''),' '.join(str(s.get('text') or '').split())[:200]) for s in q.get('steps') or [] if isinstance(s,dict)]
        steps=[s for s in steps if s[0] and s[1]][:20]
        if not steps:return self.reply(q,kit.Reply('Give steps: [{"on": control id, menu path or exact name, "text": what to do}].',ok=False))
        ask=lambda do,**more:self.app.ask(dict(do=do,app=app,**more),15,stop.is_set,q['id'])
        raw=['']
        def look():
            got=ask('read');raw[0]=got.get('text') or raw[0];return read(raw[0])
        def where(id='',menu=''):
            if not menu:
                got=ask('where',on=id);return (got['box'],0,1) if got.get('box') else None
            parts=[p.strip() for p in menu.split('>') if p.strip()];view=look();rows=coach.rows(view)
            # The furthest part that shows now is the one to press next.
            for depth in range(len(parts)-1,-1,-1):
                want=coach.flat(parts[depth].rstrip('….'));fits=[i for i,r in rows.items() if coach.flat(re.sub(r'(?:\t|\s{2,}|Ctrl\+|Alt\+|F\d).*$','',r[1]).rstrip('….'))==want and r[0].startswith(('Menu','Button','Tab','Row','Link'))]
                if fits:
                    got=ask('where',on=fits[-1] if depth else fits[0])
                    if got.get('box'):return got['box'],depth,len(parts)
            return None
        def show(**what):self.app.ask(dict(do='show',app=app,**what),5,stop.is_set,q['id'])
        guide=coach.Coach(steps,look(),look,where,show,before=int(q.get('before') or 0));self.touches=queue.Queue();note=guide.begin()
        try:
            while note is None and not stop.is_set():
                if guide.left():note='They have done nothing for a quarter of an hour. Stop here and say kindly that they can ask again any time.';break
                try:touch=self.touches.get(timeout=.25 if guide.next_look else 1)
                except queue.Empty:guide.tick();continue
                note=guide.touched(inside=touch.get('inside') is True,typed=touch.get('typed') is True,enter=touch.get('enter') is True)
        finally:self.touches=None;self.app.ask(dict(do='shown'),3,of=q['id'])
        if stop.is_set():return send(dict(id=q['id'],reply=dict(ok=False,text=guide.story(),done=len(guide.done))))
        look()
        send(dict(id=q['id'],reply=dict(ok=True,text=note+(' So far they: '+'; '.join(guide.done)+'.' if guide.done else '')+'\n'+raw[0],done=len(guide.done))))
    def run(self,lines):
        import journal;journal.forget_private()
        self.tell_kept();send(dict(ready=len(kit.TOOLS)))
        for line in lines:
            try:q=json.loads(line)
            except ValueError:continue
            if 'answer' in q:self.app.answer(q.pop('answer'),q);continue
            if q.get('do')=='stop':
                stop=self.running.get(q.get('of'))
                if stop:stop.set()
                self.waiting.pop(q.get('of'),None);continue
            if q.get('do')=='touch':
                if self.touches:self.touches.put(q)
                continue
            stop=self.running[q['id']]=threading.Event()
            def one(q=q,stop=stop):
                try:self.handle(q,stop)
                except BaseException as problem:send(dict(id=q['id'],reply=dict(ok=False,text=f'That did not work: {type(problem).__name__}: {problem}'[:400])))
                finally:self.running.pop(q['id'],None)
            threading.Thread(target=one,daemon=True).start()

def main():
    if sys.argv[1:]==['menu']:sys.stdout.reconfigure(encoding='utf-8');sys.stdout.write(menu());return
    for pipe in (sys.stdin,sys.stdout):pipe.reconfigure(encoding='utf-8',errors='replace')
    load();Host().run(sys.stdin)
if __name__=='__main__':main()
