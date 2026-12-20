"""Flick's adapter for the Freefall live loop. Never enables remote models implicitly."""
import asyncio
import json
import os
import re
import tempfile
import threading
import urllib.request
from types import SimpleNamespace

from freefall.config import Config

LOCAL = 'http://127.0.0.1:11434'
SERVICES = {'ollama':'Ollama', 'gemini':'Google Gemini', 'openai':'OpenAI'}


def local_models():
    # No system proxy or redirects outside loopback.
    class Direct(urllib.request.HTTPRedirectHandler):
        def redirect_request(self, *args):
            return None
    client = urllib.request.build_opener(urllib.request.ProxyHandler({}), Direct())
    def get(path, data=None):
        with client.open(LOCAL+path, data=data, timeout=2) as r:
            return json.load(r)
    for m in get('/api/tags')['models']:
        name=m['name']
        if 'vision' in get('/api/show',json.dumps({'model':name}).encode()).get('capabilities',[]):
            yield name


def configure(vendor, model, key, folder, live):
    if vendor not in SERVICES or not re.fullmatch(r'[a-zA-Z0-9_./:-]{1,150}', model):
        raise ValueError('Choose a vision model first.')
    cfg=Config(provider=vendor+':'+model, decider='local', dry_run=not live,
               risk_check='mutating', confirmations=True, max_turns=24, max_seconds=150,
               data_dir=folder, runs_dir=folder)
    # Isolate credentials and endpoints from unrelated installations.
    if os.environ.get('FREEFALL_'+vendor.upper()+'_BASE_URL'):
        raise ValueError('Remove the Freefall endpoint override before using Flick.')
    if vendor=='ollama':
        if 'cloud' in model.casefold():
            raise ValueError('Choose an on-device model, not a cloud tag.')
        cfg.base_urls[vendor]=LOCAL+'/v1'
        cfg.key_envs[vendor]=[]
    else:
        if not key:
            raise ValueError('Enter a key for the selected service.')
        cfg.key_envs[vendor]=['FLICK_SESSION_KEY']
    return cfg


class Session:
    def __init__(self, status, ask):
        self.status=status
        self.ask=ask
        self.stopped=threading.Event()
        self.switch=None
        self.reply=''
        self.problem=''
        self.live=False

    def bind(self,switch):
        self.switch=switch
        if self.stopped.is_set():
            self.stop()

    def stop(self):
        self.stopped.set()
        if self.switch:
            self.switch.trigger('Stopped by you')

    async def confirm(self,cmd,verdict):
        from freefall.safety.gate import describe_command
        if self.stopped.is_set():return False
        future=asyncio.get_running_loop().create_future()
        def resolve(answer):
            if not future.done():future.set_result(answer)
        loop=asyncio.get_running_loop()
        def respond(answer):
            if not loop.is_closed():loop.call_soon_threadsafe(resolve,answer)
        self.ask(describe_command(cmd)+'\n\n'+verdict.reason,respond)
        try:
            answer=await asyncio.wait_for(future,60)
            return answer is True and not self.stopped.is_set()
        except TimeoutError:
            return False

    def progress(self,msg):
        if msg.startswith(('capture unavailable','refusing','warning:','KILL SWITCH')):
            self.problem=msg
        if msg.startswith('capture:'):self.status('Reading screen')
        if msg.startswith('task:'):self.status('Planning')
        match=re.match(r'cmd (\d+\.\d+)\s+([a-z_]+)',msg)
        if match:
            self.status(('Step ' if self.live else 'Preview ')+match[1]+'   ·   '+match[2].replace('_',' ').capitalize())
        if 'REFUSED ' in msg:self.status('Action blocked')

    def result(self,result,said):
        details=list(dict.fromkeys(x for x in [*said,result.summary] if x and x.lower()!='done'))
        if result.status not in ('done','asked'):
            details.insert(0,'Stopped · '+result.status.replace('_',' '))
        if result.error:details.append(result.error)
        self.reply='\n'.join(details) or 'Completed.'
        if not self.live:self.reply='Preview only. No input sent.\n'+self.reply

    def run(self,vendor,model,key,task,live,target=None):
        from freefall.cli import _run_async
        if not task.strip():raise ValueError('Enter a request.')
        self.live=live
        if self.stopped.is_set():return 'Stopped.'
        if live and not target and '\n' not in task:
            from quick import browser_task
            result=browser_task(task,self.stopped)
            if result:return result
        args=SimpleNamespace(text=task,live=live,quiet=False,no_tap=False,no_confirm=False,
                             capture_backend='auto',voice=False,voice_file=None)
        with tempfile.TemporaryDirectory(prefix='flick-') as folder:
            cfg=configure(vendor,model,key,folder,live)
            try:
                if vendor!='ollama':os.environ['FLICK_SESSION_KEY']=key
                if target:
                    from background import read_window
                    asyncio.run(read_window(self,cfg,target,task))
                else:asyncio.run(_run_async(args,cfg,self))
            finally:
                os.environ.pop('FLICK_SESSION_KEY',None)
        if self.stopped.is_set():return 'Stopped.'
        return self.reply or self.problem or 'Could not start. Check the model and display.'

DEFAULT_MODEL='gemma3:4b'


def download_model(progress, cancelled):
    """Pull only the offered local model after the user chooses Download."""
    class NoRedirect(urllib.request.HTTPRedirectHandler):
        def redirect_request(self,*args):return None
    client=urllib.request.build_opener(urllib.request.ProxyHandler({}),NoRedirect())
    request=urllib.request.Request(LOCAL+'/api/pull',json.dumps({'model':DEFAULT_MODEL,'stream':True}).encode(),
                                   {'Content-Type':'application/json'})
    with client.open(request,timeout=90) as response:
        last=''
        for line in response:
            if cancelled.is_set():return False
            item=json.loads(line)
            if item.get('error'):raise RuntimeError(item['error'])
            if item.get('status')=='success':return True
            total=item.get('total',0)
            status=('Downloading Gemma 3 · '+str(int(100*item.get('completed',0)/total))+'% of this file'
                    if total else 'Preparing Gemma 3 · '+item.get('status','Checking files')[:48])
            if status!=last:progress(status);last=status
    raise RuntimeError('The download was interrupted. Choose Download to resume.')
