"""Serialize cu MCP actions, checking the actual front window before each step."""
import json, os, subprocess, sys

def guard(app, expected="-"):
    helper=os.path.join(os.path.dirname(os.path.realpath(__file__)), "Foreground")
    try:
        return subprocess.check_output([helper,app,expected],text=True,timeout=4).strip()
    except (OSError,subprocess.SubprocessError):
        return None

def blocked(request, count=0):
    return dict(jsonrpc="2.0", id=request["id"], result=dict(isError=True,content=[
        dict(type="text",text=f"Stopped before step {count+1}. Target window is not in front or changed. Inspect the visible window before continuing. Do not repeat completed steps.")]))

def dispatch(request, call, background=False, windows=None):
    method=request.get("method")
    if method=="tools/list":
        reply=call(request)
        for tool in reply.get("result",{}).get("tools",[]):
            if tool["name"]=="act":
                tool["description"]="Run actions on the visible front window. Focus changes stop the batch. Steps:"+tool["description"].partition("Steps:")[2]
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
        return call(dict(request,params=dict(name="state",arguments=dict(app=app))))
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
    content=[]
    for i,step in enumerate(steps):
        if i and guard(app,token)!=token:return blocked(request,i)
        part=dict(request,params=dict(params,arguments=dict(args,steps=[step])))
        reply=call(part)
        if "error" in reply or reply["result"].get("isError"):return reply
        content.extend(reply["result"].get("content",[]))
    reply["result"]["content"]=content
    return reply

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
            if name and os.path.isfile(flag+".review") and name not in ("state","screenshot","apps","menu"):
                result=blocked(req)
            elif name and os.path.isfile(flag+".review"):
                # Read-only inspection must not activate or unminimize another window.
                result=call(req)
            elif name and name not in ("open","state","screenshot","apps","act","menu"):
                result=blocked(req)
            else:
                result=dispatch(req,call,os.path.isfile(flag),windows)
            if name:
                body=result.get("result",{})
                # The audit belongs to this turn. Never persist screenshots or action arguments.
                snippets=[v.get("text","") for v in body.get("content",[]) if v.get("type")=="text"]
                observed=name in ("state","apps","open","menu") and not body.get("isError")
                entry=dict(tool=name,failed=bool(body.get('isError') or 'error' in result),observation=bool(observed and snippets),
                           text="\n".join(snippets)[:5500] if observed else "")
                with open(flag+".trace","a") as trace:print(json.dumps(entry),file=trace)
            if result is not None:output(result)
    finally:
        child.terminate()


if __name__=="__main__":main()
