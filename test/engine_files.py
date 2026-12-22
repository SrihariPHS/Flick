"""Files, in a private copy of TextEdit: panels in every view, paths, caret keys. Run it with test/engine-test.sh."""
import json,os,subprocess,sys,time
cu,A,base=sys.argv[1:];D='local.srihari.FlickTextEdit';bad=turn=0
e=subprocess.Popen([cu,'mcp'],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True);n=0
def tool(name,**a):
    global n;n+=1;t=time.time();print(json.dumps(dict(jsonrpc='2.0',id=n,method='tools/call',params=dict(name=name,arguments=a))),file=e.stdin,flush=True)
    r=json.loads(e.stdout.readline())['result'];return r['content'][0].get('text',''),bool(r.get('isError')),round((time.time()-t)*1000)
act=lambda *s:tool('act',app='FlickTextEdit',steps=list(s))
def check(ok,what,d=''):
    global bad;bad+=not ok;print('ok  ' if ok else 'FAIL',what,'' if ok else '\n    '+str(d)[-900:],flush=True)
def fresh(**mode):
    global W,turn
    subprocess.run(['pkill','-f','FlickTextEdit.app']);time.sleep(.8);turn+=1;W=f'{base}/{turn}';os.makedirs(W+'/deep/er');open(W+'/letter.txt','w').write('One line.\nTwo lines.\n')
    for k,v in mode.items():subprocess.run(['defaults','write',D,k,*v])
    subprocess.run(['open','-g','-F','-a',A]);time.sleep(1.5);act({'key':'cmd+n'})
text=lambda p:subprocess.run(['textutil','-convert','txt','-stdout',p],capture_output=True,text=True).stdout
for name,mode in (('columns','2'),('list','3'),('icons','1')):
    fresh(NSNavPanelExpandedStateForSaveMode=['-bool','true'],NSNavPanelFileListModeForSaveMode2=['-int',mode])
    o=act({'type':'Hello '+name},{'key':'cmd+s'},{'set':'Save As:','value':W+'/deep/er/'+name},{'click':'Save'});time.sleep(.6)
    f=[x for x in os.listdir(W+'/deep/er')];check(len(f)==1 and f[0].startswith(name) and 'Hello '+name in text(W+'/deep/er/'+f[0]),f'saved from the {name} view ({o[2]} ms)',(f,o))
fresh(NSNavPanelExpandedStateForSaveMode=['-bool','false']);o=act({'type':'Hello small'},{'key':'cmd+s'},{'set':'Save As:','value':W+'/deep/er/small'},{'click':'Save'});time.sleep(.6)
f=os.listdir(W+'/deep/er');check(len(f)==1,f'saved from the small panel ({o[2]} ms)',(f,o))
subprocess.run(['defaults','write',D,'NSNavPanelExpandedStateForSaveMode','-bool','true'])
o=tool('open',app='FlickTextEdit',path=W+'/letter.txt');check('Two lines.' in o[0] and o[2]<2500,f'a file opens by its path ({o[2]} ms)',o)
act({'key':'cmd+home'},{'type':'START '},{'key':'end'},{'type':' EOL'},{'key':'cmd+end'},{'type':'LAST'},{'key':'home'},{'type':'>'},{'key':'cmd+s'});time.sleep(.5)
check(open(W+'/letter.txt').read()=='START One line. EOL\nTwo lines.\n>LAST','Home and End move the caret',repr(open(W+'/letter.txt').read()))
open(W+'/two.txt','w').write('Second file.\n')
act({'key':'cmd+o'});time.sleep(.5);o=act({'type':W+'/two.txt'});p=act({'key':'return'});time.sleep(.4);s=tool('state',app='FlickTextEdit')[0];check('"Second file.' in s,'a path typed into an Open dialog opens the file, and the Return after it does no harm',(o,p,s))
act({'key':'return'});s=tool('state',app='FlickTextEdit')[0];check('"⏎Second file.' in s,'a later Return is a Return again',s);act({'key':'cmd+z'})
act({'key':'cmd+o'});time.sleep(.5);o=act({'type':W});check(o[1] and 'folder' in o[0],'a folder is refused with the reason',o);act({'key':'escape'})
o=act({'click':'Not there at all'});check(o[1] and o[2]<4000,f'a wrong name still fails soon ({o[2]} ms)',o)
subprocess.run(['pkill','-f','FlickTextEdit.app']);e.terminate();print(f'{bad} failed' if bad else 'all passed');sys.exit(bool(bad))
