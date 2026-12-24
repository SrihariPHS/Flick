"""Claude on the live lane, through the CLI the user already signed in to.

Each request gets its own CLI process with no tools, settings or saved session.
It writes the same command list as any other model on the lane. This module
translates between the CLI's stream and the app-server messages that
bridge.py already handles, so the two providers share one path.
"""
import base64, itertools, json, os, re, subprocess, tempfile, threading
import person

# Every Claude call in Flick starts with this. Fast mode is billed through the
# API instead of the user's plan, so it stays off whatever their settings say.
os.environ['CLAUDE_CODE_DISABLE_FAST_MODE']='1'
CLAUDE=['claude','-p','--settings','{"fastMode":false}']

# Too many people asking at once. It passes in seconds, unlike an allowance that has been used up.
BUSY=re.compile(r"(?i)\brate.?limit|too many requests|\b429\b|\b529\b|overloaded")
SPENT=re.compile(r'(?i)usage|credit|quota|billing')
WAITS=(1.5,4,8)

class Thread:
    def __init__(self,key,model,effort,rules,post):
        self.key=key;self.post=post;self.turn=None;self.text='';self.turns=itertools.count(1);self.cut=False
        self.child=subprocess.Popen([*CLAUDE,'--model',model,'--effort',effort,'--input-format','stream-json','--output-format','stream-json',
            '--include-partial-messages','--verbose','--tools','','--strict-mcp-config','--setting-sources','','--no-session-persistence','--system-prompt',rules],
            stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True,cwd=tempfile.gettempdir())
        self.child.stdin=person.Gate(self.child.stdin)
        threading.Thread(target=self.pump,daemon=True).start()
    def write(self,**message):
        self.child.stdin.write(json.dumps(message)+'\n');self.child.stdin.flush()
    def event(self,method,**params):self.post(dict(method=method,params=dict(threadId=self.key,**params)))
    def start(self,inputs,ack):
        self.turn=turn=f'{self.key}-{next(self.turns)}';self.text='';self.tries=0
        self.post(dict(id=ack,result=dict(turn=dict(id=turn))))
        if self.cut:self.cut=False;inputs=[dict(type='text',text='Flick cut your last reply short once it had what it needed. The person did not interrupt.'),*inputs]
        self.asked=dict(role='user',content=[block(i) for i in inputs]);self.ask(turn)
    def ask(self,turn):
        if self.turn!=turn:return
        if self.cut:self.cut=False;return self.close_turn('interrupted')
        try:self.write(type='user',message=self.asked)
        except OSError:self.close_turn('failed','Claude stopped. Check that the Claude CLI is signed in.')
    def interrupt(self):
        # Claude writes down every interruption as the person's, and then answers “since you interrupted”. When all that is
        # missing are the closing brackets, letting it finish is as quick.
        turn=self.turn
        if turn and self.text.rstrip()[-1:] in ('}',']'):
            late=threading.Timer(.4,lambda:self.turn==turn and self.cut_short());late.daemon=True;late.start()
        elif turn:self.cut_short()
    def cut_short(self):
        self.cut=True
        try:self.write(type='control_request',request_id=f'{self.turn}-stop',request=dict(subtype='interrupt'))
        except OSError:pass
    def close_turn(self,status,error=None):
        turn,self.turn=self.turn,None
        if turn:self.event('turn/completed',turn=dict(id=turn,status=status,error=dict(message=error) if error else None))
    def pump(self):
        for line in self.child.stdout:
            try:d=json.loads(line)
            except ValueError:continue
            if d.get('type')=='system' and d.get('fast_mode_state') not in (None,'off'):
                self.close_turn('failed','Claude started in fast mode, which is billed separately, so Flick stopped it.');return self.end()
            e=d.get('event') or {}
            if d.get('type')=='stream_event' and e.get('type')=='content_block_delta' and e['delta'].get('type')=='text_delta' and self.turn:
                self.text+=e['delta']['text']
                self.event('item/agentMessage/delta',turnId=self.turn,delta=e['delta']['text'])
            elif d.get('type')=='result':
                used=d.get('usage') or {};reused=used.get('cache_read_input_tokens') or 0
                self.event('thread/tokenUsage/updated',tokenUsage=dict(last=dict(inputTokens=(used.get('input_tokens') or 0)+(used.get('cache_creation_input_tokens') or 0)+reused,
                    cachedInputTokens=reused,outputTokens=used.get('output_tokens') or 0)))
                if d.get('is_error') and self.turn and not self.text and not self.cut and self.tries<len(WAITS) and BUSY.search(str(d.get('result') or '')) and not SPENT.search(str(d.get('result') or '')):
                    again=threading.Timer(WAITS[self.tries],self.ask,(self.turn,));again.daemon=True;self.tries+=1;again.start();continue
                if d.get('is_error'):self.close_turn('interrupted' if 'interrupt' in json.dumps(d).lower() or d.get('subtype')=='error_during_execution' else 'failed',str(d.get('result') or 'Claude could not answer.')[:300])
                else:
                    if self.turn and self.text.strip():self.event('item/completed',turnId=self.turn,item=dict(type='agentMessage',text=self.text))
                    self.close_turn('completed')
        self.close_turn('failed','Claude stopped. Check that the Claude CLI is signed in.')
    def end(self):
        try:self.child.terminate()
        except OSError:pass

def block(item):
    if item['type']=='text':return dict(type='text',text=item['text'])
    if item['type']=='localImage':
        with open(item['path'],'rb') as f:data=base64.b64encode(f.read()).decode()
        return dict(type='image',source=dict(type='base64',media_type='image/png',data=data))
    head,_,data=item['url'].partition(',')
    return dict(type='image',source=dict(type='base64',media_type=head[5:].partition(';')[0],data=data))

class Lane:
    """Stands in for the app-server on the messages the live lane sends."""
    def __init__(self,model,effort,rules,post):
        self.args=(model,effort,rules,post);self.post=post;self.threads={};self.count=itertools.count(1)
    def owns(self,method,params,i):
        return i==40 or str(params.get('threadId') or '').startswith('claude-')
    def send(self,method,params,i):
        if method=='thread/start':
            key=f'claude-{next(self.count)}'
            # The process in use and one spare are all that is ever needed.
            for old in list(self.threads)[:-1]:self.threads.pop(old).end()
            try:self.threads[key]=Thread(key,*self.args)
            except OSError:return self.post(dict(id=i,error=dict(message='Install and sign in to the Claude CLI.')))
            return self.post(dict(id=i,result=dict(thread=dict(id=key))))
        thread=self.threads.get(params['threadId'])
        if not thread:return self.post(dict(id=i,error=dict(message='That conversation has ended.')))
        if method=='turn/start':thread.start(params['input'],i)
        elif method=='turn/interrupt':thread.interrupt()
    def end(self):
        for thread in self.threads.values():thread.end()
