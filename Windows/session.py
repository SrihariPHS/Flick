"""Windows host for the same planner and evidence checks used by Mac Flick."""
import json,re,threading
import agent,live,background
from desktop import Desktop
from codex_lane import Server

class Session:
    def __init__(self,status,ask):
        self.status=status
        self.ask=ask
        self.stopped=threading.Event()

    def stop(self):self.stopped.set()

    def approve(self,reason):
        answered=threading.Event()
        allowed=[]
        def respond(ok):
            allowed.append(ok)
            answered.set()
        self.status('Waiting for your approval')
        self.ask('Allow this step?\n'+reason,respond)
        while not answered.wait(.1):
            if self.stopped.is_set():raise InterruptedError()
        if not allowed[0] or self.stopped.is_set():raise InterruptedError()

    def run(self,model,task,control,target=None,effort='low',fast=False,history=''):
        server=Server(self,model,fast)
        try:
            if self.stopped.is_set():raise InterruptedError()
            if target:
                match=re.fullmatch(r'(?i)(?:please )?(?:scroll|page) (up|down)[.!]?',task.strip())
                if match:return background.scroll(target,match[1].lower())
                control=False
            self.status('Reading selected window' if target else 'Reading controls')
            if target:
                image=background.capture(target)
                app=target[2];view='# window '+json.dumps(app)
            else:
                desk=Desktop(self)
                view=desk.read();app=desk.app;image=desk.image
                if control and (shortcut:=desk.shortcut(task)):
                    self.status('Using browser shortcut')
                    desk.act(dict(key=shortcut))
                    if self.stopped.wait(.18):raise InterruptedError()
                    desk.guard()
                    return 'Sent '+shortcut+'. '+('The window changed.' if desk.read()!=view else 'I couldn’t confirm the change.')
            lane=live.Live(app,view,question=not control or bool(live.QUESTION.search(task)))
            lane.hear(task)
            objective=agent.objective(agent.compact(dict(text=task,history=history)))
            self.status('Connecting to Codex')
            server.open()
            report=None
            def dispatch():
                while action:=lane.next(lambda _:True):
                    if self.stopped.is_set():raise InterruptedError()
                    if not control:raise PermissionError('Choose Control screen to make changes. No input was sent.')
                    tool,args=action
                    desk.guard()
                    if tool=='open':
                        self.status('Opening '+args['app'])
                        self.approve('Open '+args['app'])
                        desk.guard();desk.open(args['app'])
                    elif tool=='act':
                        step,=args['steps']
                        reason=desk.risk(step,task)
                        if reason:self.approve(reason)
                        self.status({'click':'Clicking a control','key':'Using a shortcut','drag':'Dragging',
                            'type':'Typing','scroll':'Scrolling','set':'Editing a field','wait':'Waiting for the app'}.get(next(iter(step)),'Using controls'))
                        desk.act(step)
                    else:raise ValueError('This operation needs a Windows control.')
                    if self.stopped.wait(.16):raise InterruptedError()
                    self.status('Checking the result')
                    if tool!='open' and desk.focus()!=desk.hwnd:raise RuntimeError('The front window changed. Check the result before continuing.')
                    fresh=desk.read()
                    lane.record(tool,args,True,fresh)
                    lane.app=desk.app
            while lane.rounds<lane.ROUNDS:
                if self.stopped.is_set():raise InterruptedError()
                lane.begin()
                self.status('Thinking' if lane.rounds==1 else 'Checking next step · '+str(lane.rounds))
                prompt='Current request: '+objective+'\n'+lane.context(lane.view)+'\n'+lane.view
                if not control:prompt+='\nRead only. Use say to answer. Do not act or claim you made changes.'
                if report:prompt+='\nLast host report: '+json.dumps(report,ensure_ascii=False)
                server.turn(lane,prompt,image,effort,dispatch)
                dispatch()
                kind,report=lane.judge()
                if kind=='finish':return report['done']
                if kind=='hard':
                    report=lane.report('Break the request into smaller steps. Inspect the latest screen and use only supported commands.')
                if lane.stuck(report):break
                if target:image=background.capture(target)
                else:
                    desk.guard()
                    lane.view=desk.read();image=desk.image
                    if lane.wait_requested(task) and not lane.joined(lane.view):
                        self.status('Waiting for the screen to change')
                        for _ in range(60):
                            if self.stopped.wait(.5):raise InterruptedError()
                            desk.guard();lane.view=desk.read();image=desk.image
                            if lane.joined(lane.view):break
                        else:return 'Still waiting for the requested change. I stopped before continuing.'
            return (lane.settle_for() or {'done':'I stopped because I couldn’t confirm the next step on screen.'})['done']
        except InterruptedError:return 'Stopped.'
        finally:server.close()
