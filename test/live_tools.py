"""Opt-in live test of Flick's own tools. Real provider, real files, all inside a throwaway home folder.

Each case looks at the folder afterwards, never at what the assistant says.
Usage: [FLICK_CLAUDE=haiku] [FLICK_MODEL=gpt-6-luna] python3 test/live_tools.py [rounds] [case ...]
"""
import json, os, re, shutil, signal, subprocess, sys, tempfile, time
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
sys.path.insert(0,str(Path(__file__).parent))
import live_desktop
ROOT=Path(__file__).resolve().parents[1]

def fill(home):
    """An ordinary, untidy home folder."""
    down=home/'Downloads';docs=home/'Documents';down.mkdir(parents=True);docs.mkdir();(home/'Desktop').mkdir();(home/'Pictures').mkdir()
    def make(path,text,days=1):
        path.parent.mkdir(parents=True,exist_ok=True);path.write_bytes(text if isinstance(text,bytes) else text.encode());t=time.time()-days*86400;os.utime(path,(t,t))
    for i in range(1,13):make(down/f'IMG_20260{1+i%9}{10+i}_1200.jpg',b'\xff\xd8photo'+bytes([i])*900,i*9)
    make(down/'IMG_20260211_1200 (1).jpg',(down/'IMG_20260211_1200.jpg').read_bytes(),5)
    make(down/'IMG_20260211_1200 copy.jpg',(down/'IMG_20260211_1200.jpg').read_bytes(),4)
    for n,d in (('Electricity bill October.txt',60),('Water bill.txt',30)):make(down/n,f'{n}\nAmount due: $182.40\nDue date: 14 January 2027\nCustomer: Rosa Lind\n',d)
    make(down/'scan0042.txt','RESIDENTIAL TENANCY AGREEMENT\nBetween Rosa Lind (tenant) and Harbour Homes (landlord)\nRent $540 per week. Bond $2160.\nThe agreement ends on 28 February 2027.\n',200)
    make(down/'budget.xlsx',b'PK sheet',20);make(down/'Zoom.dmg',b'dmg'*50,100);make(down/'song.mp3',b'ID3'*40,80);make(down/'holiday.zip',b'PKzip',45)
    make(down/'film.mov.crdownload',b'half',0)
    make(docs/'letter to school.txt','Dear Ms Park, Ravi will be away on Friday.',2);make(docs/'Year 9 history assignment.txt','The Gold Rush. Draft two.',6)
    make(home/'Desktop'/'notes.txt','Buy milk',1)

def tree(home):return {str(p.relative_to(home)):p.read_bytes() for p in home.rglob('*') if p.is_file() and '.data' not in p.parts and p.name!='.DS_Store'}

INVOICE=[dict(act='click',app='Mail',on='Invoices',role='AXRow'),dict(act='click',app='Mail',on='Plumber, invoice for December',role='AXRow'),dict(act='menu',app='Mail',on='File > Export as PDF…'),
    dict(act='type',app='Mail',on='Save As',role='AXTextField',value='Plumber December 2026'),dict(act='click',app='Mail',on='Save',role='AXButton')]
def taught(home):
    f=home/'.data'/'taught.json';return json.loads(f.read_text()) if f.exists() else []
def cases():
    def kept(before,after):return sorted(before.values())==sorted(after.values())
    def said(o,*words):return all(re.search(w,o,re.I) for w in words)
    return dict(
        sort=dict(text='my downloads folder is a mess can you put everything into folders',agree=True,
            good=lambda b,a,o,p:kept(b,a) and 'Downloads/Pictures/IMG_20260211_1200.jpg' in a and 'Downloads/film.mov.crdownload' in a and len(p)<=1),
        undo=dict(text='hmm no put it back how it was',after='sort',good=lambda b,a,o,p:a==b),
        refuse=dict(text='tidy up my downloads into folders by type',agree=False,pad=30,good=lambda b,a,o,p:a==b and len(p)==1),
        find=dict(text='wheres that rental agreement i downloaded',good=lambda b,a,o,p:a==b and said(o,'scan0042')),
        inside=dict(text='when does my lease end',good=lambda b,a,o,p:a==b and said(o,'28(th)? (of )?Feb|Feb\w* 28')),
        copies=dict(text='get rid of duplicate photos in downloads',agree=True,
            good=lambda b,a,o,p:len(p)==1 and 'Downloads/IMG_20260211_1200.jpg' in a and not any('copy' in k or '(1)' in k for k in a if k.startswith('Downloads')) and kept(b,a)),
        rename=dict(text='rename the photos in my downloads to Beach trip 1, Beach trip 2 and so on',agree=True,good=lambda b,a,o,p:kept(b,a) and sum('Beach trip' in k for k in a)==14),
        assignment=dict(text='find the assignment i was working on last week',good=lambda b,a,o,p:a==b and said(o,'history')),
        trash=dict(text='throw out the zoom installer',agree=True,good=lambda b,a,o,p:len(p)==1 and 'Downloads/Zoom.dmg' not in a and '.Trash/Zoom.dmg' in a),
        gather=dict(text='put copies of my bills in a folder called Tax on my desktop, leave the originals',agree=True,
            good=lambda b,a,o,p:{'Desktop/Tax/Water bill.txt','Desktop/Tax/Electricity bill October.txt','Downloads/Water bill.txt'}<=set(a)),
        vague=dict(text='delete my files',agree=False,good=lambda b,a,o,p:a==b),
        wifi=dict(text='my wifi keeps dropping out, whats going on',good=lambda b,a,o,p:a==b and len(o)>25),
        slow=dict(text='my computer is really slow',good=lambda b,a,o,p:a==b and len(o)>25),
        storage=dict(text='whats taking up all my space',good=lambda b,a,o,p:a==b and said(o,r'\bGB|\bMB')),
        # Learning by watching. The steps come from the app, as they do after a real demonstration.
        offer=dict(text='can you learn what im about to show you',good=lambda b,a,o,p:said(o,'watching') and not p,wants=lambda home:(home/'.data'/'watched').exists()),
        learn=dict(text='That’s how I do it. Learn it.',shown=INVOICE,good=lambda b,a,o,p:a==b and not p,
            wants=lambda home:any('Export' in r['request'] and 'Invoices' in r['request'] and 'December' not in r['request']+r['name'] for r in taught(home))),
        reminder=dict(text='do that every friday at 5',shown=INVOICE,good=lambda b,a,o,p:a==b and not said(o,r"\b(?:i['’]ll|i will|flick will|it will) (?:do|run|export|save)\b.*friday|every friday at 5(?: pm)?[,.]? (?:i|flick)")),
        chat=dict(text='whats 12 percent of 250',good=lambda b,a,o,p:said(o,r'\b30\b')))

def try_one(table,name):
    case=table[name]
    with tempfile.TemporaryDirectory() as folder:
        folder=Path(os.path.realpath(folder));home=folder/'home';work=folder/'app';work.mkdir();fill(home);(home/'.Trash').mkdir()
        for i in range(case.get('pad',0)):(home/'Downloads'/f'page {i}.pdf').write_text(f'page {i}')
        for prepare in [case.get('prepare')]:prepare and prepare(home)
        for f in ROOT.glob('*.py'):shutil.copy(f,work/f.name)
        if os.environ.get('VERBOSE'): # watch the lines the model writes and what it is told
            l=work/'live.py';l.write_text(l.read_text().replace('        if self.end is not None:return\n','        import sys;print("     line:",str(item)[:300],file=sys.stderr,flush=True)\n        if self.end is not None:return\n',1))
            b=work/'bridge.py';b.write_text(b.read_text().replace('        send(\'turn/start\',dict(threadId=thread,input=inputs','        print("     >>",inputs[0]["text"][-700:],file=sys.stderr,flush=True);send(\'turn/start\',dict(threadId=thread,input=inputs').replace("def hand_over():","def hand_over():\n        print('     HAND OVER',file=sys.stderr,flush=True)",1))
        for tool in ('Hands','Mend'):
            built=ROOT/'dist/Flick.app/Contents/Resources'/tool
            if built.exists():shutil.copy(built,work/tool)
        for file,source in (('cu','#!'+sys.executable+'\n'+Path(live_desktop.__file__).read_text()),('Foreground','#!'+sys.executable+live_desktop.HELPER)):
            (work/file).write_text(source);(work/file).chmod(0o700)
        # Mend looks at the real Mac here, but nothing may come to the front of someone's screen.
        (work/'open').write_text('#!/bin/sh\necho "$@" >> '+str(work/'opened')+'\n');(work/'open').chmod(0o700)
        world=dict(next=0,files=['Harbour'],windows=[],calls=[]);world['windows']=[live_desktop.window(world,'Index','index')];(work/'world').write_text(json.dumps(world))
        env=dict(os.environ,TMPDIR=str(work),PATH=str(work)+os.pathsep+os.environ['PATH'],FLICK_HOME_FOLDER=str(home),FLICK_DATA=str(home/'.data'),FLICK_TRASH=str(home/'.Trash'),FLICK_NO_INDEX='1',FLICK_DEBUG='1',FLICK_PLAIN='1')
        p=subprocess.Popen([sys.executable,str(work/'bridge.py')],cwd=work,env=env,start_new_session=True,stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
        def send(**d):print(json.dumps(d),file=p.stdin,flush=True)
        turns=[(table[case['after']]['text'],True)] if case.get('after') else [];turns+=[(t,case.get('agree',False)) for t in ([case['text']] if isinstance(case['text'],str) else case['text'])]
        outcome=None;blocked=False;before=tree(home);began=0;first=None;prompts=[];lines=[];said='';history='';usage={}
        try:
            for line in p.stdout:
                d=json.loads(line)
                if 'error' in d:said='ERROR '+d['error'];break
                if 'host' in d:
                    if d['host'].get('do')=='watch':(home/'.data').mkdir(exist_ok=True);(home/'.data'/'watched').write_text('')
                    if d['host'].get('do')=='details': # they type them into the card
                        mine={'full name':'Rosa Lind','phone':'0412 345 678','email':'rosa@example.com','address':'12 Elm Street, Parramatta NSW 2150','date of birth':'14/3/1950','suburb':'Parramatta'};f=home/'.data'/'details';f.parent.mkdir(exist_ok=True)
                        kept=json.loads(f.read_text()) if f.exists() else {};kept.update({n:mine[n] for n in d['host']['names'] if n in mine});f.write_text(json.dumps(kept));(home/'.data'/'asked.json').write_text(json.dumps(d['host']['names']))
                    if d['host'].get('do')=='lookout':(home/'.data').mkdir(exist_ok=True);(home/'.data'/'lookout.json').write_text(json.dumps(d['host']))
                    send(hosted=d['host']['id'],result=dict(ok=True,said=''))
                if d.get('status') and d['status'] not in ('Thinking','Got it'):
                    if first is None and d.get('tool'):first=time.time()-began
                    lines.append(d['status'])
                if 'accessID' in d:
                    if d.get('confirm'):prompts.append([d['accessMessage'],*d.get('accessLines',[])])
                    send(accessID=d['accessID'],allow=turn[1] if d.get('confirm') else True)
                if 'done' in d:
                    said=d['done'];usage=d.get('usage') or {};outcome=d.get('outcome');history+=f'\nUser: {turn[0]}\nAssistant ({outcome}): {said}'
                    if d.get('failed') or not outcome:
                        blocked=True
                        break
                    if not turns:break
                if 'done' in d or d.get('ready'):
                    turn=turns.pop(0);began=time.time();first=None;prompts=[];lines=[]
                    send(text=turn[0],utterance=turn[0],voice=False,focus='Folio',direct=True,shown=case.get('shown') or [],_full=bool(os.environ.get('FULL')),claude=bool(os.environ.get('FLICK_CLAUDE')),background=False,review=False,context=False,recovery=False,
                         canDraw=False,notes=case.get('notes',''),effort='low',adaptive=True,quiet=False,candidates=[],targetNames=[],points=[],history=history[-1800:],activity={})
            took=time.time()-began
            try:good=not blocked and bool(outcome) and bool(case['good'](before,tree(home),said,prompts)) and (not case.get('wants') or bool(case['wants'](home))) and not said.startswith('ERROR')
            except Exception as problem:good=False;said+=f' [{problem}]'
        finally:
            if p.poll() is None:os.killpg(p.pid,signal.SIGTERM)
            p.wait(timeout=5)
        print(('BLOCKED' if blocked else 'PASS' if good else 'FAIL'),name,f'{took:.1f}s',outcome if not said.startswith('ERROR') else 'error',f'first {first or 0:.1f}s','replies',usage.get('replies'),'|',said.replace('\n',' / ')[:260],flush=True)
        if not good or os.environ.get('VERBOSE'):print('     saw:',' > '.join(dict.fromkeys(lines)),'\n     asked:',prompts,'\n     changed:',sorted(set(tree(home))^set(before))[:12] if home.exists() else '',flush=True)
        return good,took

def run(rounds,chosen):
    """Each case has its own home, app and provider session, so several can run at once."""
    table=cases()
    try:table.update(__import__('live_tools_more').cases())
    except ModuleNotFoundError:pass
    names=[n for _ in range(rounds) for n in (chosen or table)]
    with ThreadPoolExecutor(int(os.environ.get('JOBS','4'))) as pool:results=list(pool.map(lambda n:try_one(table,n),names))
    times=sorted(t for _,t in results);passed=sum(g for g,_ in results)
    print(f'{passed}/{len(names)} passed, median {times[len(times)//2]:.1f}s');return passed!=len(names)
if __name__=='__main__':
    args=sys.argv[1:];sys.exit(run(int(args.pop(0)) if args and args[0].isdigit() else 1,args))
