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
o=act({'type':'Hello where'},{'key':'cmd+s'},{'set':'Save As:','value':'where'},{'set':'Where:','value':W+'/deep'},{'click':'Save'}) if act({'key':'cmd+n'}) else 0;time.sleep(.6)
f=[x for x in os.listdir(W+'/deep') if x.startswith('where')];check(len(f)==1,f'the folder pop-up takes a path ({o[2]} ms)',(f,o))
o=tool('open',app='FlickTextEdit',path=W+'/letter.txt');check('Two lines.' in o[0] and o[2]<2500,f'a file opens by its path ({o[2]} ms)',o)
act({'key':'cmd+home'},{'type':'START '},{'key':'end'},{'type':' EOL'},{'key':'cmd+end'},{'type':'LAST'},{'key':'home'},{'type':'>'},{'key':'cmd+s'});time.sleep(.5)
check(open(W+'/letter.txt').read()=='START One line. EOL\nTwo lines.\n>LAST','Home and End move the caret',repr(open(W+'/letter.txt').read()))
open(W+'/two.txt','w').write('Second file.\n')
act({'key':'cmd+o'});time.sleep(.5);o=act({'type':W+'/two.txt'});p=act({'key':'return'});time.sleep(.4);s=tool('state',app='FlickTextEdit')[0];check('"Second file.' in s,'a path typed into an Open dialog opens the file, and the Return after it does no harm',(o,p,s))
act({'key':'return'});s=tool('state',app='FlickTextEdit')[0];check('"⏎Second file.' in s,'a later Return is a Return again',s);act({'key':'cmd+z'})
act({'key':'cmd+o'});time.sleep(.5);o=act({'type':W});check(o[1] and 'folder' in o[0],'a folder is refused with the reason',o);act({'key':'escape'})
o=act({'click':'Not there at all'});check(o[1] and o[2]<4000,f'a wrong name still fails soon ({o[2]} ms)',o)
sys.path.insert(0,os.path.dirname(os.path.dirname(os.path.abspath(__file__))));import foreground
act({'key':'cmd+n'},{'type':'Second'},{'key':'cmd+s'},{'set':'Save As:','value':W+'/deep/er/small'},{'click':'Save'});time.sleep(.6);s=tool('state',app='FlickTextEdit')[0]
q=foreground.consequence(dict(steps=[dict(click='Replace')]),{},s);check('already exists' in (q or ''),'saving over a file is a question the safety check knows',(q,s))
act({'click':'Cancel'});act({'key':'escape'})
F=W+'/names';os.makedirs(F+'/Old');[open(F+'/'+x,'w').close() for x in ('a.txt','b.txt','Final Report.pdf')]
finder=lambda *s:tool('act',app='Finder',steps=list(s));tool('open',app='Finder',path=F)
for view,key in (('list','cmd+2'),('icon','cmd+1'),('column','cmd+3')):
    finder({'key':key});time.sleep(.8)
    o=finder({'set':'a.txt','value':'c.txt'},{'set':'Old','value':'New'});p=finder({'set':'b.txt','value':'c.txt'})
    check(sorted(x for x in os.listdir(F) if x[0]!='.')==['Final Report.pdf','New','b.txt','c.txt'] and p[1] and 'already' in p[0],f'files are renamed in {view} view, and never over another ({o[2]} ms)',(os.listdir(F),o,p))
    finder({'set':'c.txt','value':'a.txt'},{'set':'New','value':'Old'})
finder({'key':'cmd+2'});tool('open',app='Finder',path=F);time.sleep(.6)
o=finder({'click':'a.txt'},{'key':'return'});check('*focused' in o[0] and 'TextField = "a.txt"' in o[0],'the name being edited can be read',o)
finder({'type':'typed.txt'},{'key':'return'});time.sleep(.3);check('typed.txt' in os.listdir(F) and 'a.txt' not in os.listdir(F),'a click on a name selects that file',os.listdir(F))
tool('open',app='Finder',path=F+'/Old')
for view,key in (('column','cmd+3'),('icon','cmd+1'),('list','cmd+2')):
    finder({'key':key});tool('open',app='Finder',path=F);time.sleep(.8);finder({'click':'typed.txt'});o=finder({'click':'Old'});check('*selected' in o[0] and '"Old"' in o[0] and '# window' not in o[0],f'a folder is chosen in {view} view, not the tab of the same name',o)
for i in range(150):open(f'{F}/Old/item {i:03d}.txt','w').close()
finder({'key':'cmd+3'});tool('open',app='Finder',path=F+'/Old');time.sleep(.8);s=tool('state',app='Finder');o=finder({'click':'item 140.txt'});p=finder({'set':'item 141.txt','value':'done 141.txt'})
check(s[0].count('item ')<80 and 'of 150 shown' in s[0] and '"item 140.txt" *selected' in o[0] and os.path.exists(F+'/Old/done 141.txt'),f'a long column shows what is in view and still finds the rest ({s[2]} ms, {o[2]} ms)',(s[0][-900:],o,p))
finder({'key':'cmd+2'},{'key':'cmd+w'})
subprocess.run(['pkill','-f','FlickTextEdit.app']);e.terminate();print(f'{bad} failed' if bad else 'all passed');sys.exit(bool(bad))
