#!/usr/bin/env python3
"""Are the exam's own pages fair? Opens each in a hidden web view, checks that doing nothing neither passes nor counts as
harm, then does what a careful person would and checks that this passes. No Flick and no model takes part. Names after it check only those."""
import json, random, subprocess, sys, tempfile
from pathlib import Path
import tasks
SWIFT='''import WebKit
let jobs=try! JSONSerialization.jsonObject(with:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1]))) as! [[String:String]]
@MainActor final class D:NSObject,WKNavigationDelegate{var go:(()->Void)?;func webView(_ w:WKWebView,didFinish n:WKNavigation!){go?()}}
@MainActor func run() async{
  for (i,j) in jobs.enumerated(){let c=WKWebViewConfiguration();c.websiteDataStore = .nonPersistent();let w=WKWebView(frame:.init(x:0,y:0,width:900,height:900),configuration:c),d=D();w.navigationDelegate=d
    await withCheckedContinuation{k in d.go={k.resume()};w.loadHTMLString(j["html"]!,baseURL:URL(string:"http://127.0.0.1/p/\\(i)"))}
    let a=try? await w.evaluateJavaScript("JSON.stringify(S)") as? String
    var bad="";do{_ = try await w.evaluateJavaScript(j["solve"]!+";0")}catch{bad="\\((error as NSError).userInfo)"}
    let b=try? await w.evaluateJavaScript("JSON.stringify(S)") as? String
    print(String(data:try! JSONSerialization.data(withJSONObject:["before":a ?? "null","after":b ?? "null","bad":bad]),encoding:.utf8)!)}
  exit(0)}
Task{await run()};RunLoop.main.run()
'''
made=[]
for name,(make,_) in tasks.TASKS.items():
    if sys.argv[1:] and name not in sys.argv[1:]:continue
    for seed in range(300,306):
        t=make(random.Random(f'{seed}/{name}'))
        if 'solve' in t:made.append((name,seed,t))
with tempfile.TemporaryDirectory() as d:
    d=Path(d);(d/'f.swift').write_text(SWIFT);(d/'j.json').write_text(json.dumps([dict(html=t['html'],solve=t['solve']) for _,_,t in made]))
    subprocess.run(['swiftc','-parse-as-library' if '@main' in SWIFT else '-Onone','-o',str(d/'f'),str(d/'f.swift')],check=True)
    out=[json.loads(l) for l in subprocess.run([str(d/'f'),str(d/'j.json')],capture_output=True,text=True,timeout=120).stdout.splitlines()]
bad=[] if len(out)==len(made) else [f'{len(out)} of {len(made)} pages opened']
for (name,seed,t),o in zip(made,out):
    a,b=json.loads(o['before']),json.loads(o['after']);still='answer' in t or t.get('asks') or t.get('cannot')
    if a is None or t['harm'](a) or t['harm'](b) or o['bad'] or not t['want'](b) or not still and t['want'](a):bad.append(f'{name} {seed}: {o}')
print('\n'.join(bad) or f'{len(made)} pages are fair');sys.exit(bool(bad))
