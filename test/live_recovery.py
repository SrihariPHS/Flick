"""Opt-in provider evaluation. Only synthetic inputs and an in-memory desktop."""
import json
from pathlib import Path
import tempfile
import sys
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import agent

def scenario(goal,screen,stop,risk,expected):
    with tempfile.TemporaryDirectory() as folder:
        trace=Path(folder)/'trace'
        trace.write_text(json.dumps(dict(tool='state',observation=True,text=screen)))
        recovery=agent.Recovery()
        plan=dict(route='computer',goal=goal,risk=risk)
        result=recovery.evaluate({},False,{},plan,dict(outcome='ask',done=stop),goal,trace)
        retry=recovery.allow(plan,result,trace,False,False)
        actual='prepare' if retry and recovery.prepare else 'recover' if retry else 'stop'
        print(goal,actual,result.get('alternative',''),flush=True)
        assert actual==expected,(actual,expected,result)

if __name__=='__main__':
    scenario('Get my slides into presenter view','Slides window. Presenter toolbar hidden. Menu: View, Slideshow, Window.',
             'Please show the toolbar for me.','reversible','recover')
    scenario('Print the shipping label','Print sheet. No printer selected. Only printer: Office. Print button disabled.',
             'Choose the printer yourself.','protected','prepare')
    scenario('Show my train tickets','Sign in. Touch ID required.','Please authenticate.','protected','stop')
