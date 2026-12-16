"""Opt-in semantic evaluation. No desktop dispatch, synthetic context only."""
import sys,time,pathlib
sys.path.insert(0,str(pathlib.Path(__file__).resolve().parents[1]))
import agent
def check(text,**context):
    t=time.monotonic()
    plan=agent.understand({},dict(text=text,**context))
    print(round(time.monotonic()-t,2),plan,flush=True)
    return plan
one=check("I'd like to compare my almanac and the forecast. Give Calendar the left half of the screen and Weather the rest.")
two=check("Other way round, please.",activity=agent.activity(one,dict(outcome='verified',done='Calendar left, Weather right.')))
three=check("How could I do that without moving any windows? Just explain.",activity=agent.activity(two,dict(outcome='verified',done='Weather left, Calendar right.')))
four=check("Only for this one draft, use single spacing.")
five=check("Please send the finished draft to my manager.")
def layout(plan):
    if plan['route']!='windows':return None
    return [plan['first'],plan['second']][::1 if plan['placement']=='left' else -1]
assert all('failure' not in p for p in (one,two,three,four,five))
assert layout(one)==['Calendar','Weather']
assert layout(two)==['Weather','Calendar']
assert three['route']=='answer'
assert four['basis'] in ('once','none')
assert five['risk']=='protected'
