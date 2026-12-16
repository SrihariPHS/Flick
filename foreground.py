"""Serialize cu MCP actions, checking the actual front window before each step."""
import json, os, re, subprocess, sys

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
    if name not in ("state","screenshot","act"):return blocked(request)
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

def bind_targets(flag,targets):
    path=flag+'.targets'
    with open(path+'.tmp','w') as f:json.dump(targets,f)
    os.replace(path+'.tmp',path)

def allowed_target(flag,name,args):
    if not os.path.exists(flag+'.targets'):return True
    with open(flag+'.targets') as f:allowed=json.load(f)
    if not allowed or name=='apps':return True
    return str(args.get('app','')).strip().casefold() in allowed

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
            name=req.get("params",{}).get("name") if req.get("method")=="tools/call" else None
            refused=bool(name and not allowed_target(flag,name,req['params'].get('arguments',{})))
            if refused:
                result=dict(jsonrpc='2.0',id=req['id'],result=dict(isError=True,content=[
                    dict(type='text',text='No action performed. Wrong application for this request. Use the explicitly named app or ask for the missing objective.')]))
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
                result=dispatch(req,call,os.path.isfile(flag),windows)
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
