"""Serialize cu MCP actions, checking the actual front window before each step."""
import json, os, re, subprocess, sys, queue, threading, time

def guard(app, expected="-"):
    helper=os.path.join(os.path.dirname(os.path.realpath(__file__)), "Foreground")
    try:
        return subprocess.check_output([helper,app,expected],text=True,timeout=4).strip()
    except (OSError,subprocess.SubprocessError):
        return None

def blocked(request, count=0):
    return dict(jsonrpc="2.0", id=request["id"], result=dict(isError=True,content=[
        dict(type="text",text=f"Stopped before step {count+1}. Target window is not in front or changed. Inspect the visible window before continuing. Do not repeat completed steps.")]))

def row_cells(text):
    """Map a visible label ID to its containing table cell, never by label alone."""
    cells={}
    parent=None
    for line in text.splitlines():
        match=re.match(r'^(e\d+) (\w+)\[(r\d+,c\d+)\](.*)$',line)
        if not match:
            parent=None
            continue
        element,role,position,extra=match.groups()
        if role=='Cell':
            parent=None if '(disabled)' in extra else (element,position)
        elif parent and parent[1]==position and role=='StaticText' and '(disabled)' not in extra:
            cells[element]=parent[0]
        else:
            parent=None
    return cells

def state_text(reply):
    return '\n'.join(item.get('text','') for item in reply.get('result',{}).get('content',[])
                     if item.get('type')=='text')

def observation(text):
    # Detail panels and action buttons frequently follow long sidebars.
    if len(text)<=12000:return text
    return text[:6000]+'\n[... omitted ...]\n'+text[-6000:]

def selection_error(request):
    return dict(jsonrpc='2.0',id=request['id'],result=dict(isError=True,content=[
        dict(type='text',text='No selection made. Inspect fresh state and choose a visible StaticText ID inside a Cell. Use selectRow as a single step.')]))

def dispatch(request, call, background=False, windows=None):
    method=request.get("method")
    if method=="tools/list":
        reply=call(request)
        for tool in reply.get("result",{}).get("tools",[]):
            if tool["name"]=="act":
                tool["description"]="Run actions on the visible front window. Focus changes stop the batch. Returns fresh window state after the last step. To select a list item use a single {selectRow:\"eN\"} step with its StaticText ID, which resolves the enclosing Cell and returns fresh state. Steps:"+tool["description"].partition("Steps:")[2]
        return reply
    if method!="tools/call":return call(request)
    if windows is None:windows={}
    if background:
        windows.clear()
        return call(request)
    params=request["params"]
    name=params["name"]
    args=params.get("arguments",{})
    app=args.get("app")
    if name=="apps" or (name=="screenshot" and not app):return call(request)
    if not app:return blocked(request)
    if name=="open":
        reply=call(request)
        if reply.get("result",{}).get("isError"):return reply
        token=guard(app)
        if not token:return blocked(request)
        windows[app]=token
        # The original open response may describe the window before activation.
        after=call(dict(request,params=dict(name="state",arguments=dict(app=app))))
        return after if guard(app,token)==token else blocked(request)
    if name not in ("state","screenshot","act","menu"):return blocked(request)
    previous=windows.get(app) if name=="act" else None
    token=guard(app,previous or "-")
    if not token or (previous and token!=previous):return blocked(request)
    windows[app]=token
    if name!="act":
        reply=call(request)
        return reply if guard(app,token)==token else blocked(request)
    steps=args.get("steps",[])
    if not steps:return blocked(request)
    if any('selectRow' in step for step in steps):
        if len(steps)!=1 or set(steps[0])!={'selectRow'} or not isinstance(steps[0]['selectRow'],str):
            return selection_error(request)
        read=dict(request,params=dict(name='state',arguments=dict(app=app)))
        fresh=call(read)
        if 'error' in fresh or fresh['result'].get('isError'):return fresh
        cell=row_cells(state_text(fresh)).get(steps[0]['selectRow'])
        if not cell:return selection_error(request)
        if guard(app,token)!=token:return blocked(request)
        click=dict(request,params=dict(params,arguments=dict(app=app,steps=[dict(click=cell)])))
        reply=call(click)
        if 'error' in reply or reply['result'].get('isError'):return reply
        if guard(app,token)!=token:return blocked(request,1)
        after=call(read)
        return after if guard(app,token)==token else blocked(request,1)
    for i,step in enumerate(steps):
        if i and guard(app,token)!=token:return blocked(request,i)
        part=dict(request,params=dict(params,arguments=dict(args,steps=[step])))
        reply=call(part)
        if "error" in reply or reply["result"].get("isError"):return reply
    # The action delta is not proof. Read the same guarded window immediately,
    # without a second model turn. Never expose action arguments as evidence.
    if guard(app,token)!=token:return blocked(request,len(steps))
    after=call(dict(request,params=dict(name="state",arguments=dict(app=app))))
    return after if guard(app,token)==token else blocked(request,len(steps))

def preparation_allowed(name,args):
    if name in ('state','apps','open','screenshot'):return True
    steps=args.get('steps')
    return (name=='act' and isinstance(steps,list) and len(steps)==1 and isinstance(steps[0],dict)
            and set(steps[0])=={'selectRow'} and isinstance(steps[0]['selectRow'],str))

def visible_context(desktop,app):
    """Read through the action connection so element IDs share its lifetime."""
    reply=desktop.rpc('flick/observe',dict(app=app))
    token=reply.get('token')
    text=reply.get('text','')
    if not token or not text.strip() or '(no windows)' in text:return None
    if re.search(r'(?i)securetextfield|passwordfield|password field',text):return None
    if len(text)>5600:text=text[:2800]+'\n[... omitted ...]\n'+text[-2800:]
    return dict(app=app,token=token,text=text)

def bind_window(flag,view):
    path=flag+'.window'
    with open(path+'.tmp','w') as f:
        json.dump([view['app'],view['token']] if view else None,f)
    os.replace(path+'.tmp',path)

def first_window_matches(flag,name,args):
    path=flag+'.window'
    if not os.path.exists(path) or name=='apps':return True
    with open(path) as f:bound=json.load(f)
    if not bound:return True
    app,token=bound
    if str(args.get('app','')).casefold()!=app.casefold():return True
    return guard(app,token)==token

def bind_targets(flag,targets):
    path=flag+'.targets'
    with open(path+'.tmp','w') as f:json.dump(targets,f)
    os.replace(path+'.tmp',path)

def allowed_target(flag,name,args):
    if not os.path.exists(flag+'.targets'):return True
    with open(flag+'.targets') as f:allowed=json.load(f)
    if not allowed or name=='apps':return True
    return str(args.get('app','')).strip().casefold() in allowed

class Desktop:
    """One guarded MCP connection per bridge, with tools bound at thread start."""
    def __init__(self,proxy):
        self.child=subprocess.Popen([sys.executable,*proxy],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
        self.sequence=0
        self.replies=queue.Queue()
        def collect():
            try:
                for line in self.child.stdout:self.replies.put(json.loads(line))
            finally:self.replies.put(None)
        threading.Thread(target=collect,daemon=True).start()
        self.rpc('initialize',dict(protocolVersion='2024-11-05',capabilities={},clientInfo=dict(name='Flick',version='1')))
        self.rpc('notifications/initialized',{},notify=True)
        tools=self.rpc('tools/list',{})['tools']
        self.specs=[dict(type='function',name='flick_mac_'+t['name'],description=t['description'],
                         inputSchema=t['inputSchema'],deferLoading=False) for t in tools
                    if t['name'] in ('apps','state','act','open','screenshot','menu')]

    def rpc(self,method,params,notify=False):
        self.sequence+=1
        msg=dict(jsonrpc='2.0',method=method,params=params)
        if not notify:msg['id']=self.sequence
        print(json.dumps(msg),file=self.child.stdin,flush=True)
        if notify:return
        deadline=time.monotonic()+{'flick/observe':1.5,'tools/call':25}.get(method,6)
        while True:
            try:reply=self.replies.get(timeout=max(0,deadline-time.monotonic()))
            except queue.Empty:
                # Only speculative reads may be abandoned without ending the session.
                # A late reply has a different id and cannot satisfy the next call.
                if method=='flick/observe':return {}
                self.child.terminate()
                raise RuntimeError('Mac controls timed out. Check current state before continuing.')
            if reply is None:break
            if reply.get('id')==self.sequence and 'method' not in reply:
                return reply.get('result',dict(isError=True,content=[dict(type='text',text='Tool failed; check actual state.')]))
        raise EOFError('Mac controls disconnected')

    def invoke(self,name,args):
        reply=self.rpc('tools/call',dict(name=name,arguments=args))
        items=[]
        for item in reply.get('content',[]):
            if item['type']=='text':items.append(dict(type='inputText',text=item['text']))
            if item['type']=='image':items.append(dict(type='inputImage',imageUrl='data:'+item['mimeType']+';base64,'+item['data']))
        return dict(success=not reply.get('isError'),contentItems=items)

def observe(req,call,flag):
    app=req['params']['app']
    if not allowed_target(flag,'state',dict(app=app)):return {}
    token=guard(app,'observe')
    if not token:return {}
    read=dict(req,method='tools/call',params=dict(name='state',arguments=dict(app=app)))
    reply=call(read)
    if 'error' in reply or reply['result'].get('isError') or guard(app,token)!=token:return {}
    return dict(token=token,text=state_text(reply))

def main():
    child=subprocess.Popen([sys.argv[1],"mcp"],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
    def output(msg):print(json.dumps(msg),flush=True)
    def call(msg):
        print(json.dumps(msg),file=child.stdin,flush=True)
        if "id" not in msg:return
        for line in child.stdout:
            reply=json.loads(line)
            if reply.get("id")==msg["id"] and "method" not in reply:return reply
            output(reply)
        raise EOFError()
    windows={}
    try:
        for line in sys.stdin:
            req=json.loads(line)
            flag=sys.argv[2]
            if req.get('method') in ('flick/reset','flick/observe'):
                if req['method']=='flick/reset':
                    windows.clear()
                    value={}
                else:value=observe(req,call,flag)
                output(dict(jsonrpc='2.0',id=req['id'],result=value))
                continue
            name=req.get("params",{}).get("name") if req.get("method")=="tools/call" else None
            refused=bool(name and not allowed_target(flag,name,req['params'].get('arguments',{})))
            if name and os.path.exists(flag+'.checking'):
                output(blocked(req));continue
            if refused:
                result=dict(jsonrpc='2.0',id=req['id'],result=dict(isError=True,content=[
                    dict(type='text',text='No action performed. Wrong application for this request. Use the explicitly named app or ask for the missing objective.')]))
            elif name and not first_window_matches(flag,name,req['params'].get('arguments',{})):
                result=blocked(req)
            elif name and os.path.isfile(flag+".review") and name not in ("state","screenshot","apps","menu"):
                result=blocked(req)
            elif name and os.path.isfile(flag+".review"):
                # Read-only inspection must not activate or unminimize another window.
                result=call(req)
            elif name and os.path.isfile(flag+".prepare") and not preparation_allowed(name,req["params"].get("arguments",{})):
                result=selection_error(req)
            elif name and name not in ("open","state","screenshot","apps","act","menu"):
                result=blocked(req)
            else:
                if name=='act' and os.path.exists(flag+'.window'):
                    with open(flag+'.window') as f:bound=json.load(f)
                    target=req['params']['arguments'].get('app','')
                    if bound and target.casefold()==bound[0].casefold():windows[target]=bound[1]
                result=dispatch(req,call,os.path.isfile(flag),windows)
                if name=='act' and not result.get('result',{}).get('isError') and 'error' not in result:
                    bind_window(flag,None)
            if name and not refused:
                body=result.get("result",{})
                # The audit belongs to this turn. Never persist screenshots or action arguments.
                snippets=[v.get("text","") for v in body.get("content",[]) if v.get("type")=="text"]
                observed=(name in ("state","apps","open","menu") or
                          (name=="act" and not os.path.isfile(flag))) and not body.get("isError") and 'error' not in result
                entry=dict(tool=name,failed=bool(body.get('isError') or 'error' in result),observation=bool(observed and snippets),
                           text=observation("\n".join(snippets)) if observed else "")
                with open(flag+".trace","a") as trace:print(json.dumps(entry),file=trace)
            if result is not None:output(result)
    finally:
        child.terminate()


if __name__=="__main__":main()
