"""A healthy make-believe Mac, with whatever a test changes. No command it is given reaches a real one."""
import json, os, sys, time
import mend

PS='  PID  %CPU    RSS     ELAPSED COMM\n'
class Fake(getattr(mend,'RealMac',mend.Mac)):
    """A healthy desktop Mac, with whatever a test changes."""
    def __init__(self,**change):
        super().__init__();self.asked=[];self.tools=[];self.open={'Safari':501}
        self.free=300e9;self.web=(True,0,False);self.dns=True;self.joins=True;self.crashes=[];self.jobs=[];self.big={}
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
        if a[0]=='networksetup' and a[1]=='-setairportpower':
            self.said['-getairportpower']=f'Wi-Fi Power (en0): {a[3].capitalize()}'
            # It joins the network it knows, if there is one here.
            if self.joins:
                self.said['route']='gateway: 10.0.0.1\n interface: en0' if a[3]=='on' else '';self.web=(a[3]=='on',0,False);self.dns=a[3]=='on'
            return 0,''
        if a[0]=='open':self.open[a[-1]]=999;return 0,''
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

