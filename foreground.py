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
            result=dispatch(req,call,os.path.isfile(sys.argv[2]),windows)
            if result is not None:output(result)
    finally:
        child.terminate()


# Only navigate by exact, unambiguous labels in the currently visible browser.
def navigation(text):
    import re
    m=re.fullmatch(r"(?i)(?:(?:yo|hey|flick|please|can you)[ ,]+)*(?:click|press|tap)(?: on)? (?:the )?(home|subscriptions|library|history|explore|trending|shorts|notifications)(?: (?:button|link|tab))?(?: and then click \1 again)?[.!?]*",text.strip())
    return (m[1].lower(),2 if "again" in text.lower() else 1) if m else None

def direct(app,text):
    import re,time,shutil
    route=navigation(text)
    if not route or app not in ("Safari","Google Chrome") or not shutil.which("cu"):return
    label,count=route
    def read():
        return subprocess.check_output(["cu","state",app],text=True,timeout=3)
    def target(state):
        if label=="home" and "YouTube" in state and 'Link "YouTube Home"' in state:
            return re.findall(r'^(e\d+) Link "YouTube Home"',state,re.M)
        return re.findall(r'^\s*(e\d+) (?:Link|Button|Tab|RadioButton) "'+label+r'"(?: |$)',state,re.I|re.M)
    def evidence(state):
        return [line for line in state.splitlines() if re.search(r'^# window|Address and search bar|Smart Search Field|WebArea "',line)]
    attempted=False
    try:
        for n in range(count):
            for retry in range(2):
                token=guard(app)
                if not token:continue
                before=read()
                ids=target(before)
                if len(ids)!=1:break
                if guard(app,token)==token:break
            else:return dict(outcome="blocked",done="The browser lost focus before the click.")
            if len(ids)!=1:
                if not attempted:return
                return dict(outcome="partial",done="The second target was no longer unique.")
            attempted=True
            result=subprocess.check_output(["cu","act",app,json.dumps([dict(click=ids[0])])],text=True,timeout=4)
            if not result.startswith("did: click"):break
            for delay in (.14,.32,.5):
                time.sleep(delay)
                if guard(app,token)!=token:return dict(outcome="partial",done="The window changed after dispatch. I stopped.")
                after=read()
                if evidence(before)!=evidence(after) or re.search(r'(?im)^e\d+ (?:Tab|Link|Button|RadioButton) "'+label+r'".*(?:\*selected| = "1")',after):break
            else:break
        else:return dict(outcome="verified",done="Observed navigation to "+label.title()+".")
    except (OSError,subprocess.SubprocessError):
        if not attempted:return
    return dict(outcome="partial",done="I couldn’t confirm the click. I didn’t repeat it.")

if __name__=="__main__":main()
