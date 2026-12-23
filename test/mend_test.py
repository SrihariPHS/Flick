"""Mend on make-believe Macs: what it says is wrong, what it stays quiet about, and whether a repair is believed.

No command here touches this Mac. python3 test/mend_test.py
"""
import json, os, sys, tempfile, time
sys.path.insert(0,os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import mend

PS='  PID  %CPU    RSS     ELAPSED COMM\n'
class Fake(mend.Mac):
    """A healthy desktop Mac, with whatever a test changes."""
    def __init__(self,**change):
        super().__init__();self.asked=[];self.tools=[];self.open={'Safari':501}
        self.free=300e9;self.web=(True,0,False);self.dns=True;self.crashes=[];self.jobs=[];self.big={}
        self.devices=[dict(id=1,name='MacBook Pro Speakers',transport='builtin',output=True,input=False,volume=.5,muted=False),dict(id=2,name='MacBook Pro Microphone',transport='builtin',output=False,input=True,inputVolume=.7)]
        self.out,self.mic=1,2
        self.said={'ps':PS+' 501   3.0 400000 01:00:00 Safari\n   1   1.0  90000 01:00:00 WindowServer\n','kern.memorystatus_vm_pressure_level':'1\n','vm.swapusage':'total = 1M  used = 100.00M  free = 1M','kern.boottime':'{ sec = %d, usec = 1 }'%(time.time()-86400),
                   'therm':'Note: No thermal warning level has been recorded','batt':"Now drawing from 'AC Power'",'assertions':'','route':'gateway: 10.0.0.1\n interface: en0','-listallhardwareports':'Hardware Port: Wi-Fi\nDevice: en0\n','-getairportpower':'Wi-Fi Power (en0): On',
                   'ping':'3 packets transmitted, 3 packets received, 0.0% packet loss\nround-trip min/avg/max/stddev = 1/3.0/5/1 ms','--nc':'','--proxy':'','lpstat-p':'','lpstat-v':'','lpstat-d':'no system default destination','ioreg':'','csrutil':'status: enabled.','spctl':'assessments enabled'}
        self.profiles={};self.settings={};self.fails=set()
        for k,v in change.items():
            if k=='said':self.said.update(v)
            else:setattr(self,k,v)
    def run(self,*a,timeout=6):
        self.asked.append(a)
        if a[0] in self.fails:return 1,''
        if a[0]=='lpstat':return 0,self.said['lpstat-p' if a[1]=='-p' else 'lpstat'+a[1]]
        if a[0]=='defaults':v=self.settings.get((a[2],a[3])) if len(a)>3 else None;return (0,v) if v else (1,'')
        if a[0]=='cupsenable':self.said['lpstat-p']=self.said['lpstat-p'].replace('disabled since','is idle.  enabled since');return 0,''
        if a[0]=='networksetup' and a[1]=='-setairportpower':self.said['-getairportpower']=f'Wi-Fi Power (en0): {a[3].capitalize()}';return 0,''
        if a[0]=='open':self.open[a[2]]=999;return 0,''
        for key in (a[0],*a[1:]):
            if key in self.said:return 0,self.said[key]
        return 0,''
    def profile(self,kind,timeout=8):return self.profiles.get(kind,[])
    def tool(self,*a,timeout=12):
        self.tools.append(a)
        if a[0]=='audio':return dict(ok=True,devices=[dict(d) for d in self.devices],output=self.out,input=self.mic)
        if a[0]=='running':return dict(ok=True,running=a[1] in self.open,pid=self.open.get(a[1],0))
        if a[0]=='quit':
            if a[1] in self.fails:return dict(ok=False,error='still open')
            self.open.pop(a[1],None);return dict(ok=True)
        if a[0] in ('output','input'):
            if a[0] in self.fails:return dict(ok=True)   # claims success, changes nothing
            hit=next((d['id'] for d in self.devices if d['name']==a[1]),0);setattr(self,'out' if a[0]=='output' else 'mic',hit);return dict(ok=bool(hit))
        if a[0]=='mute':next(d for d in self.devices if d['id']==self.out)['muted']=a[1]=='on';return dict(ok=True)
        if a[0]=='volume':next(d for d in self.devices if d['id']==self.out)['volume']=int(a[1])/100;return dict(ok=True)
        return dict(ok=False)
    def disk(self):return type('D',(),dict(free=self.free,total=500e9))
    def online(self):return self.web
    def resolves(self,name=''):return self.dns
    def reports(self,days=7):return self.crashes
    def agents(self):return self.jobs
    def sizes(self,budget=4):return self.big

passed=0
def check(name,ok,shown=''):
    global passed
    if not ok:print('FAILED',name,'\n  ',shown);sys.exit(1)
    passed+=1
def look(words,mac,area=None):
    r=mend.examine([area] if area else mend.areas(words),words,mac);return r,{f['id']:f for f in r['found']}
def causes(r):return [f['id'] for f in r['found'] if f['sure']!='note']

# What people really say reaches the right checks.
for words,want in {
    'My computer is really slow.':'speed','My Wi-Fi keeps disconnecting.':'network','My printer isn’t working.':'printer','My headphones aren’t connecting.':'bluetooth','My microphone doesn’t work in meetings.':'sound',
    'My laptop battery is draining too quickly.':'battery','My computer is overheating.':'heat','I have no storage left.':'storage','My monitor isn’t being detected.':'display','Word keeps crashing':'apps',
    'My camera isn’t working.':'camera','My phone isn’t connecting to my computer.':'usb','I accidentally changed something and don’t know how to fix it.':'settings','the internet is broken again':'network',
    'nothing comes out of the speakers, there’s no sound':'sound','people cant hear me on zoom':'sound','it says my disk is full':'storage','my mac keeps restarting by itself':'health','photos stopped syncing to icloud':'sync','why is the fan so loud, it’s hot':'heat',
    'everything is upside down when I scroll, something is wrong':'settings','the page won’t load, is my wifi ok':'network'}.items():
    check('routes: '+words,want in mend.areas(words),mend.areas(words))
# Ordinary requests must not pay for a check.
for words in ('Open Calculator','open the camera app','turn up the volume','print this','send Sam a message saying the printer is great','what’s the weather','make the text bigger','play some music','connect to the office wifi','update the budget spreadsheet',
              'write an email about battery recycling','find my notes about networks','draw a computer','close this window','Save that to Downloads'):
    check('leaves alone: '+words,mend.areas(words)==[],mend.areas(words))
check('a check-up looks broadly',len(mend.areas('what’s wrong with my mac?'))>=4)

# A healthy Mac is not given a problem.
r,f=look('my computer is slow',Fake());check('healthy: slow',causes(r)==[],r['found'])
r,f=look('my wifi keeps dropping',Fake());check('healthy: network',causes(r)==[] and 'the internet is reachable' in r['fine'],r)
r,f=look('no sound',Fake());check('healthy: sound',causes(r)==[],r['found'])
r,f=look('',Fake(),'health');check('healthy: health',causes(r)==[],r['found'])
r,f=look('',Fake(),'settings');check('healthy: settings',causes(r)==[],r['found'])

# Causes, not symptoms.
busy=PS+' 77 390.0 900000 01:00 Google Chrome Helper (Renderer)\n 78 20.0 100000 01:00 Google Chrome\n 9 160.0 5000 01:00 mds_stores\n 12 99.0 5000 01:00 node\n'
r,f=look('slow',Fake(said={'ps':busy},open={'Google Chrome':78}),'speed')
check('one name for all of Chrome',any('Google Chrome is using' in x['title'] and x.get('fix')==dict(repair='quit',target='Google Chrome') for x in r['found']),r['found'])
check('Spotlight is explained, never closed',any('Spotlight' in x['because'] and 'fix' not in x for x in r['found']))
check('a tool is never offered for closing',all('fix' not in x for x in r['found'] if x['title'].startswith('node')),r['found'])
r,f=look('slow',Fake(said={'kern.memorystatus_vm_pressure_level':'4'}),'speed');check('memory',f['memory']['sure']=='cause')
r,f=look('',Fake(free=2e9),'storage');check('full disk',f['disk-full']['sure']=='cause')
r,f=look('',Fake(said={'therm':'CPU_Speed_Limit \t= 62'}),'heat');check('heat','62%' in f['heat']['because'])
r,f=look('',Fake(said={'ioreg':'"BatteryInstalled" = Yes\n"CycleCount" = 1104\n"AppleRawMaxCapacity" = 3000\n"DesignCapacity" = 4500','batt':"Now drawing from 'Battery Power'\n -InternalBattery-0 (id=1)\t41%; discharging; 1:20"}),'battery')
check('worn battery','67%' in f['battery-worn']['title'],f)
r,f=look('',Fake(),'battery');check('no battery',f['no-battery']['sure']=='note')

r,f=look('',Fake(said={'route':'','-getairportpower':'Wi-Fi Power (en0): Off'},web=(False,0,False),dns=False),'network')
check('Wi-Fi off',f['wifi-off']['sure']=='cause' and f['wifi-off']['fix']['repair']=='wifi-on' and 'no-network' not in f,r)
r,f=look('',Fake(web=(False,0,False),dns=False),'network');check('the fault is past the router','internet-down' in f and 'router-silent' not in f,r)
r,f=look('',Fake(web=(False,0,False),dns=False,fails={'ping'}),'network');check('router silent','router-silent' in f,r)
r,f=look('',Fake(web=(True,0,True)),'network');check('hotel sign-in page',f['sign-in-page']['sure']=='cause')
r,f=look('',Fake(web=(True,3000,False)),'network');check('wrong clock','50 minutes' in f['clock']['because'])
r,f=look('',Fake(web=(False,0,False),said={'--nc':'* (Connected) X VPN (a) "Work VPN"'}),'network');check('VPN',f['vpn']['sure']=='likely')
wifi=[dict(spairport_airport_interfaces=[dict(_name='en0',spairport_current_network_information=dict(spairport_signal_noise='-84 dBm / -92 dBm',spairport_network_channel='6 (2GHz, 20MHz)'))])]
r,f=look('my wifi keeps dropping',Fake(profiles=dict(SPAirPortDataType=wifi)));check('weak signal',f['weak-wifi']['sure']=='cause')

buds=dict(id=3,name='Mum’s AirPods',transport='bluetooth',output=True,input=True,volume=.5,muted=False,inputVolume=.5)
m=Fake();m.devices.append(buds);r,f=look('no sound in my headphones',m,'sound');check('wrong speaker',f['other-output']['fix']==dict(repair='output',target='Mum’s AirPods'),r)
m=Fake();m.devices[0]['muted']=True;r,f=look('there is no sound',m,'sound');check('muted',f['muted']['sure']=='cause' and 'mic-permission' not in f)
m=Fake(mic=0);m.devices=m.devices[:1];r,f=look('they can’t hear me',m,'sound');check('no microphone','no-mic' in f and 'muted' not in f)
m=Fake();m.devices.append(dict(id=9,name='Meeting Audio',transport='virtual',output=True,input=True));m.mic=9
r,f=look('microphone not working',m,'sound');check('a pretend microphone',f['odd-input']['fix']['target']=='MacBook Pro Microphone',r)
r,f=look('',Fake(profiles=dict(SPBluetoothDataType=[dict(controller_properties=dict(controller_state='attrib_off'))])),'bluetooth');check('Bluetooth off','bluetooth-off' in f)
r,f=look('my Bose headphones won’t connect',Fake(profiles=dict(SPBluetoothDataType=[dict(controller_properties=dict(controller_state='attrib_on'),device_not_connected=[{'Bose QC':{}},{'Old Mouse':{}}])])),'bluetooth')
check('names the one asked about','Bose QC' in f['not-connected']['title'] and 'Mouse' not in f['not-connected']['title'],f)

paper='printer HP_Envy disabled since Mon Dec 21 -\n\tPaused\nHP_Envy-12  sam  1024  Mon\nHP_Envy-13  sam  1024  Mon\n'
r,f=look('',Fake(said={'lpstat-p':paper,'lpstat-v':'device for HP_Envy: ipp://10.0.0.9/ipp'}),'printer')
check('paused printer','2 documents waiting' in f['printer-paused']['because'] and 'printer-away' not in f,r)
crash=dict(app='Word',version='16.9',kind='crash',reason='Segmentation fault: 11',application=True,when=time.time()-60,path='')
r,f=look('word keeps crashing',Fake(crashes=[crash,crash,dict(crash,app='Nook')]));check('only the app asked about',[x['app'] for x in r['found'] if x['id']=='crashing']==['Word'],r)
r,f=look('',Fake(settings={('com.apple.universalaccess','stickyKey'):'1'}),'settings');check('Sticky Keys','changed-stickyKey' in f)

# A check that breaks says so, and never counts as fine.
class Broken(Fake):
    def disk(self):raise OSError('gone')
r,_=look('',Broken(),'storage');check('a broken check is not good news',r['fine']==[] and 'did not finish' in r['unknown'][0],r)
class Slow(Fake):
    def disk(self):time.sleep(1.5);return super().disk()
t=time.monotonic();r=mend.examine(['storage','settings'],'',Slow(),budget=.3);check('a slow check is left behind',time.monotonic()-t<1.2 and r['unknown'] and r['fine'],r)
said=[];mend.examine(['speed','network'],'',Fake(),say=said.append);check('says what it is doing',said and said[0]=='Checking what is slowing the Mac down')

# Repairs: asked for exactly, believed only when read back, and put back afterwards.
m=Fake();m.devices.append(dict(buds));s=mend.Mend(m)
check('asks in plain words',s.question('output','Mum’s AirPods')=='Play sound through Mum’s AirPods?')
check('refuses what is not there',s.question('output','Nothing') is None and s.question('nonsense','x') is None and s.question('volume','500') is None and s.question('restart-part','launchd') is None)
check('never offers to close Finder',s.question('quit','Finder') is None)
noted=[];e=s.fix('output','Mum’s AirPods',noted=lambda *a:noted.append((a,m.out)))
check('switched and confirmed',e['worked'] and m.out==3 and e['before']=='MacBook Pro Speakers',e)
check('noted before it changed',noted==[(('Play sound through Mum’s AirPods','MacBook Pro Speakers'),1)],noted)
check('put back',s.restore('output','Mum’s AirPods','MacBook Pro Speakers') and m.out==1)
m.fails.add('output');mend.REPAIRS['output'].settle=.5
e=s.fix('output','Mum’s AirPods');check('a claim of success is not success',e['ran'] and not e['worked'] and not e['undo'] and 'Do not say it is fixed' in mend.told(e),e)
check('nor when putting back',not s.restore('output','x','Mum’s AirPods'))
m.fails.clear();m.open['Notes']=4
e=s.fix('quit','Notes');check('quit',e['worked'] and 'Notes' not in m.open);s.restore('quit','Notes',dict(app='Notes'));check('opened again','Notes' in m.open)
m.open['Pages']=5;m.fails.add('Pages');t=time.monotonic();e=s.fix('quit','Pages');check('an app that stays open',not e['worked'] and 'Never force' in mend.told(e) and time.monotonic()-t<1.5,e)
m.said['lpstat-p']=paper;e=s.fix('printer-resume','HP_Envy');check('printer resumed',e['worked'],e)
m=Fake(said={'-getairportpower':'Wi-Fi Power (en0): Off'});s=mend.Mend(m);e=s.fix('wifi-on','en0');check('Wi-Fi on',e['worked'] and s.restore('wifi-on','en0','off') and 'Off' in m.said['-getairportpower'])

# The same, the way the model reaches it.
import kit, journal, escalate
with tempfile.TemporaryDirectory() as d:
    os.environ['FLICK_DATA']=d
    m=Fake();m.devices.append(dict(buds));mend.Mac=lambda:m
    lines=[];job=lambda private=False:kit.Job(lines.append,private=private)
    r=kit.call('mend.check',dict(problem='no sound in my headphones, my password is hunter2, mail sam@example.com'),job());check('check',r.ok and 'fix "output"' in r.text,r)
    check('tells the finding',lines[-1]=='Sound plays through MacBook Pro Speakers, not Mum’s AirPods',lines)
    mend.REPAIRS['output'].settle=2
    r=kit.call('mend.fix',dict(repair='output',target='Mum’s AirPods'),job());check('a gentle repair runs, with undo',r.ok and r.ask is None and r.undoable and m.out==3,r)
    r=kit.call('undo','',job());check('undo',r.ok and m.out==1 and journal.entries()==[],r)
    r=kit.call('mend.fix',dict(repair='quit',target='Safari'),job());check('a disruptive one asks',r.ask and r.ask.question.startswith('Close Safari?') and 'Safari' in m.open,r)
    r=kit.settle(r.ask.go(job()),job(),True);check('and runs after yes','Safari' not in m.open and 'confirmed' in r.text,r)
    r=kit.call('mend.fix',dict(repair='rm -rf',target='/'),job());check('only repairs on the list',not r.ok and r.ask is None,r)
    r=kit.call('mend.settings','../../evil',job());check('only pages on the list',not r.ok)
    r=kit.call('help.summary',dict(person='Sam'),job());text='\n'.join(r.ask.lines)
    check('a page to review',r.ask.question=='Copy this to send to Sam?' and 'no sound in my headphones' in text and 'Changed and confirmed' in text and 'Put back' in text,text)
    check('without secrets','hunter2' not in text and 'sam@example.com' not in text,text)
    sent=[];escalate.run=lambda *a,put=None:sent.append((a,put)) or True
    check('nothing moves before yes',sent==[])
    r=kit.settle(r.ask.go(job()),job(),True);check('then exactly what was shown',sent==[(('pbcopy',),text)] or sys.platform=='win32',sent)
    check('the record is private',oct(os.stat(escalate.path()).st_mode&0o777)=='0o600')
    os.unlink(escalate.path());kit.call('mend.check',dict(problem='no sound'),job(True));check('a private session leaves no record',not os.path.exists(escalate.path()))
    r=kit.call('help.summary',{},job());check('nothing to say yet',not r.ok)
    escalate.tandem=lambda:None;r=kit.call('help.tandem',{},job());check('no Tandem',not r.ok and 'FaceTime' in r.text)
    escalate.tandem=lambda:'/Applications/Tandem.app';r=kit.call('help.tandem',{},job());check('Tandem asks first',r.ask and 'Nobody is connected' in r.ask.lines[0])
text=mend.brief(mend.examine(['storage'],'',Fake(free=2e9)));check('the evidence reads plainly','CAUSE FOUND: The disk is almost full' in text and '[settings "storage"]' in text,text)
print(f'{passed} Mend checks passed')
