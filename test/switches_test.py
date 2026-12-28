import sys,unittest
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import arithmetic,kit,mend,switches
class FakeMac:
    """A Mac that is made up here, so nothing real changes."""
    state={}
    def forget(self):pass
    def sound(self):return {}
    def text(self,*a):return 'Wi-Fi Power (en0): '+('On' if self.state['wifi'] else 'Off')
    def run(self,*a):self.state['wifi']=a[-1]=='on';return 0,''
    def tool(self,name,value):
        if value=='get':return {'is':self.state[name]} if self.state.get(name) is not None else {}
        if name=='volume':self.state['volume']=int(value)/100
        elif name=='mute':self.state['muted']=value=='on'
        else:self.state[name]=int(value) if value.isdigit() else value=='on'
        return dict(ok=True)
class Job:
    private=False
    def __init__(self):self.back=[]
    def undo(self,*a):self.back.append(a)
class Switches(unittest.TestCase):
    def setUp(self):
        FakeMac.state=dict(dark=False,brightness=50,volume=.5,muted=False,wifi=True)
        self.old=(mend.Mac,mend._volume,mend._muted,mend.wifi_port)
        mend.Mac,mend._volume,mend._muted,mend.wifi_port=FakeMac,lambda m:m.state['volume'],lambda m:m.state['muted'],lambda m:'en0'
    def tearDown(self):mend.Mac,mend._volume,mend._muted,mend.wifi_port=self.old
    def test_each_switch_and_its_way_back(self):
        for what,value,said in (('dark mode','on','Dark mode is on.'),('Dark Mode','off','Dark mode is off.'),('light mode','on','Dark mode is off.'),('volume','80','Volume is at 80%.'),('volume','up','Volume is at 95%.'),
                                ('brightness','down','Brightness is at 35%.'),('brightness','70%','Brightness is at 70%.'),('mute','on','Sound is off.'),('sound','on','Sound is on.'),('wifi','off','Wi-Fi is off.')):
            job=Job();self.assertEqual(switches.change(job,what,value).text,said)
            for _,tool,args in job.back:self.assertEqual(tool,'mac.set');before=args['value'];self.assertTrue(before)
    def test_turning_it_up_unmutes(self):
        FakeMac.state['muted']=True;switches.change(Job(),'volume','up');self.assertFalse(FakeMac.state['muted'])
    def test_what_it_cannot_do_is_said(self):
        for what,value in (('volume','300'),('dark mode','maybe'),('fan','on')):
            with self.assertRaises(kit.Refused):switches.change(Job(),what,value)
        FakeMac.state['brightness']=None
        with self.assertRaises(kit.Refused):switches.change(Job(),'brightness','up')
    def test_a_percentage_inside_a_sum(self):
        for q,a in (('whats 15% of 240 plus 12','48'),('100 minus 20% of 50','90'),('15% of 240','36'),('20% off 80','64')):self.assertEqual(arithmetic.answer(q),a)
        self.assertIsNone(arithmetic.fill('You owe {=A+B}'))
        self.assertEqual(arithmetic.fill('{=60+75} = {=135}, so {=135/5} each'),'135, so 27 each');self.assertEqual(arithmetic.fill('5 = 5.5, {=2+3}'),'5 = 5.5, 5')
if __name__=='__main__':unittest.main()
