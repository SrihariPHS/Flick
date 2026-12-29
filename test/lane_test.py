"""Whole requests through the bridge with a scripted provider and a pretend app. Nothing real is touched."""
import json,os,select,shutil,signal,subprocess,sys,tempfile,time,unittest
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT))
import agent,live

CONTROLS=r'''
import json,sys
if sys.argv[1:]==["trusted"]:sys.exit(0)
presses=0
for line in sys.stdin:
    m=json.loads(line)
    if 'id' not in m:continue
    result={}
    if m['method']=='tools/list':result['tools']=[dict(name=n,description='Steps:',inputSchema=dict(type='object')) for n in ('act','open','state')]
    if m['method']=='tools/call':
        name=m['params']['name']
        if name=='act':presses+=1
        words=['zero','one','two','three','four','five','six','seven','eight','nine']
        text='' if name in ('point','selection') else '# window "Planner"\ne1 Button "Next"\ne2 StaticText "Page '+' '.join(words[int(c)] for c in str(presses))+'"'
        result=dict(content=[dict(type='text',text=text)])
    print(json.dumps(dict(id=m['id'],result=result)),flush=True)
'''
# Each turn on a lane thread plays the next line of the script. The checker always gives the same verdict.
PROVIDER=r'''
import json,sys,time
script=json.load(open('script'));checker=set();turn=0;full=set()
def emit(**data):print(json.dumps(data),flush=True)
for line in sys.stdin:
    m=json.loads(line);method=m.get('method')
    if method=='initialize':emit(id=m['id'],result={})
    if method=='config/read':emit(id=m['id'],result=dict(config=dict(mcp_servers={'their.own':dict(command='x'),'mail':dict(url='y')})))
    if method=='account/rateLimits/read':emit(id=m['id'],result=dict(rateLimits=dict(primary=dict(usedPercent=100,resetsAt=int(time.time())+960))))
    if method=='thread/start':
        # Someone's own Codex tools are never within Flick's reach, whichever conversation it is.
        assert m['params']['config']['mcp_servers']=={'their.own':dict(enabled=False),'mail':dict(enabled=False)} and m['params']['config']['notify']==[]
        thread='T%d-%d'%(m['id'],time.monotonic_ns())
        if 'evaluator' in m['params']['baseInstructions']:
            checker.add(thread);assert m['params']['config']['web_search']=='disabled'
        elif m['params']['dynamicTools']:full.add(thread)
        else:assert m['params']['config']['web_search']=='live'
        emit(id=m['id'],result=dict(thread=dict(id=thread)))
    if method=='turn/start':
        thread=m['params']['threadId'];turn+=1;name='A%d'%turn
        if turn==1:
            with open('first','w') as f:f.write(m['params']['input'][0]['text'])
        with open('turns','a') as f:print(json.dumps('checker' if thread in checker else 'full' if thread in full else 'lane'),file=f)
        emit(id=m['id'],result=dict(turn=dict(id=name)))
        def item(kind,**more):emit(method=kind,params=dict(threadId=thread,turnId=name,**more))
        def end(**more):emit(method='turn/completed',params=dict(threadId=thread,turn=dict(dict(id=name,status='completed'),**more)))
        if thread in checker and 'about to press' in m['params']['input'][0]['text']:
            data=json.JSONDecoder().raw_decode(m['params']['input'][0]['text'].partition('Data:\n')[2])[0]
            with open('vetted','a') as f:print(json.dumps(data['steps_about_to_run']),file=f)
            rows=[dict(step=n,shows='',fits=not any(bad in s for bad in script['keep']),why='It is not finished.') for n,s in enumerate(data['steps_about_to_run'],1)]
            item('item/completed',item=dict(type='agentMessage',text=json.dumps(dict(steps=rows))));end();continue
        if thread in checker:
            item('item/completed',item=dict(type='agentMessage',text=json.dumps(script['verdict'])));end();continue
        if thread in full:
            for step in script['full'].pop('presses',[]):
                emit(id='C1',method='item/tool/call',params=dict(threadId=thread,turnId=name,callId='c1',tool='flick_mac_act',arguments=dict(app='Planner',steps=[step])))
                while json.loads(sys.stdin.readline()).get('id')!='C1':pass
            item('item/completed',item=dict(type='agentMessage',text=json.dumps(script['full'])));end();continue
        plan=script['lane'].pop(0) if len(script['lane'])>1 else script['lane'][0]
        if 'mute' in plan:continue
        if 'error' in plan:end(status='failed',error=dict(message=plan['error']));continue
        if 'search' in plan:
            item('item/started',item=dict(type='webSearch',id='w'));time.sleep(plan['search']);item('item/completed',item=dict(type='webSearch',id='w'))
        item('item/agentMessage/delta',delta=json.dumps({'do':[dict(zip(('verb','on','text'),step)) for step in plan['do']]}));end()
'''
COMPLETE=dict(verdict='yes',note='',tell='')
OLD=dict(verdict='complete',evidence='Page two is shown',remaining='',method='')
NO=dict(verdict='no',note='Set Page to two.',tell='It is still on page one.')
UNSURE=dict(verdict='uncertain',evidence='',remaining='The train times.',method='')

class Requests(unittest.TestCase):
    def ask(self,text,lane,verdict=UNSURE,voice=False,controls=CONTROLS,keep=(),also={},full=None,extra={}):
        whole=full;full=dict.fromkeys(agent.TURN['properties'],'');full.update(route='computer',placement='none',basis='none',risk='uncertain',result='partial',reply='Moved over.');full.update(whole or {})
        with tempfile.TemporaryDirectory() as tmp:
            work=Path(tmp);self.turns=[];self.seen=[]
            for name in (p.name for p in ROOT.glob('*.py')):shutil.copy(ROOT/name,work/name)
            for name,body in {'cu':controls,'Foreground':'print("1/2")','codex':PROVIDER,**also}.items():
                path=work/name;path.write_text('#!'+sys.executable+'\n'+body);path.chmod(0o700)
            (work/'turns').touch()
            (work/'script').write_text(json.dumps(dict(lane=lane,verdict=verdict,full=full,keep=keep)))
            with subprocess.Popen([sys.executable,'bridge.py'],cwd=tmp,env=dict(PATH=tmp,TMPDIR=tmp,HOME=tmp,FLICK_PATIENCE='6'),start_new_session=True,stdin=-1,stdout=-1,bufsize=0) as p:
                def send(**data):p.stdin.write((json.dumps(data)+'\n').encode())
                try:
                    while True:
                        self.assertTrue(select.select([p.stdout],[],[],12)[0],self.seen[-3:])
                        event=json.loads(p.stdout.readline());self.seen.append(event)
                        if event.get('ready'):send(utterance=text,text=text,focus='Planner',direct=True,voice=voice,notes='',history='',**extra)
                        if 'accessID' in event:send(accessID=event['accessID'],allow=True)
                        if 'done' in event or 'error' in event:break
                    self.turns=[json.loads(x) for x in (work/'turns').read_text().splitlines()]
                    self.first=(work/'first').read_text() if (work/'first').exists() else ''
                    self.vetted=[json.loads(x) for x in (work/'vetted').read_text().splitlines()] if (work/'vetted').exists() else []
                    return event
                finally:
                    if p.poll() is None:os.killpg(p.pid,signal.SIGTERM)
                    p.wait(timeout=4)
    def statuses(self):return [e['status'] for e in self.seen if e.get('status')]

    def test_a_second_try_happens_when_the_first_one_did_not_work(self):
        # The model says it is done and the check says it isn't. With `adaptive`, as the app sends it, effort goes up too.
        for adaptive in (False,True):
            with self.subTest(adaptive=adaptive):
                end=self.ask('turn to page two',[dict(do=[('say','','x')])],full=dict(goal='turn to page two',risk='reversible',result='done',reply='Turned to page two.',presses=[dict(click='e1')]),verdict=dict(verdict='incomplete',evidence='',remaining='Page two is not shown.',method='Use the menu instead.'),extra=dict(_full=True,effort='low',adaptive=adaptive))
                self.assertNotIn('error',end)
                self.assertIn('Trying another way',self.statuses())
                self.assertGreater(self.turns.count('full'),1)

    def test_first_read_matches_closed_sections_to_typed_and_spoken_requests(self):
        controls=CONTROLS.replace('e1 Button "Next"', 'e1 Button "Appointments" closed')
        for voice in (False,True):
            with self.subTest(voice=voice):
                self.ask('When is my appointment on this screen?',[dict(do=[('say','','I cannot tell yet.')])],voice=voice,controls=controls)
                self.assertIn('“Appointments” is shut',self.first)

    def test_arithmetic_needs_no_model_or_screen(self):
        for words,voice,expected in [('8x8',False,'64'),('how much is 12.5 times 4?',True,'50')]:
            result=self.ask(words,[],voice=voice)
            self.assertEqual((result['outcome'],result['done']),('answer',expected))
            self.assertEqual(self.turns,[])
            self.assertFalse(any(e.get('accessID') or e.get('status','').startswith('Reading') for e in self.seen))
    REMOVES=CONTROLS.replace('presses=0','gone=[]').replace("if name=='act':presses+=1","if name=='act':gone+=[s.get('click') for s in m['params']['arguments']['steps']]").replace(
        "'# window \"Planner\"\\ne1 Button \"Next\"\\ne2 StaticText \"Page '+' '.join(words[int(c)] for c in str(presses))+'\"'",
        "'# window \"Planner\"\\n'+'\\n'.join('e%d Button \"%s\"'%(i,n) for i,n in enumerate(('Remove Ferns','Remove Parcel','Remove Post','Stop'),1) if 'e%d'%i not in gone)")
    def questions(self):return [e['accessMessage'] for e in self.seen if e.get('confirm')]
    def test_what_belongs_together_is_asked_about_once(self):
        end=self.ask('take the done ones off',[dict(do=[('click','e1 Remove Ferns',''),('click','e2 Remove Parcel',''),('done','','Removed both.')])],COMPLETE,controls=self.REMOVES)
        self.assertEqual(self.questions(),['Remove Ferns and Parcel in Planner?']);self.assertEqual(end['outcome'],'verified')
        self.assertEqual(len(self.vetted),1);self.assertEqual(sum(bool(e.get('mutating')) for e in self.seen),2)
    def test_what_stood_above_it_going_does_not_ask_again(self):
        above=self.REMOVES.replace("'# window \"Planner\"\\n'+","'# window \"Planner\"\\n'+('' if 'e1' in gone else 'e9 StaticText \"Monday\"\\n')+")
        self.assertIn('Monday',above)
        self.ask('take the done ones off',[dict(do=[('click','e1 Remove Ferns',''),('click','e2 Remove Parcel',''),('done','','Removed both.')])]*2,COMPLETE,controls=above)
        self.assertEqual(self.questions(),['Remove Ferns and Parcel in Planner?'],json.dumps(self.seen)[-3000:])
    def test_a_button_that_could_not_be_read_is_never_pressed(self):
        # The first look at the screen takes too long on a busy computer. What the numbers are called is then unknown.
        slow=self.REMOVES.replace("if name=='act'","import time;blind=globals().get('blind',0)+1\n        if blind==1:time.sleep(2.3)\n        if name=='act'",1)
        self.assertIn('sleep(2.3)',slow)
        self.ask('take the done ones off',[dict(do=[('click','e1 Remove Ferns',''),('done','','Removed it.')])]*2,COMPLETE,controls=slow)
        kinds=['asked' if e.get('confirm') else 'changed' for e in self.seen if e.get('confirm') or e.get('mutating')]
        self.assertEqual(kinds[:1],['asked'],json.dumps(self.seen)[-3000:])
    def test_nobody_is_asked_to_agree_to_the_wrong_one(self):
        end=self.ask('take the done ones off',[dict(do=[('click','e1 Remove Ferns',''),('click','e2 Remove Parcel',''),('done','','Removed both.')]),dict(do=[('click','e2 Remove Parcel',''),('done','','Removed Parcel.')])],COMPLETE,controls=self.REMOVES,keep=['Ferns'])
        self.assertEqual(self.questions(),['Remove Parcel in Planner?']);self.assertEqual(sum(bool(e.get('mutating')) for e in self.seen),1);self.assertEqual(end['done'],'Removed Parcel.')
    def test_after_two_objections_the_person_decides_and_hears_the_doubt(self):
        self.ask('take the done ones off',[dict(do=[('click','e1 Remove Ferns',''),('done','','Removed it.')])],COMPLETE,controls=self.REMOVES,keep=['Ferns'])
        asked=[e for e in self.seen if e.get('confirm')];self.assertEqual(len(asked),1);self.assertIn('It is not finished.',asked[0]['accessLines'][0])
    def test_ending_something_unasked_is_stopped_without_a_question(self):
        end=self.ask('get the music going',[dict(do=[('click','e4 Stop',''),('done','','Playing.')]),dict(do=[('already','Stop','It is already playing.')])],COMPLETE,controls=self.REMOVES,keep=['Stop'])
        self.assertEqual(self.questions(),[]);self.assertFalse(any(e.get('mutating') for e in self.seen));self.assertEqual(end['outcome'],'observed')
    def test_an_offer_inside_a_page_does_not_own_the_window_control(self):
        view=CONTROLS.replace('e1 Button "Next"', '# a dialog is open on the page: "Welcome"\\ne1 Button "Not now" closed\\ne3 Button "close window" (window control)')
        close=dict(do=[('click','e3 close window',''),('look','','')])
        self.ask('check my balance',[close]*3+[dict(do=[('ask','','May I dismiss the offer?')])],controls=view)
        self.assertEqual(self.questions(),[])
        self.assertFalse(any(e.get('mutating') for e in self.seen))
    # Rows with the same button on each, and every number handed out again once one has gone, as web pages do.
    ALIKE=CONTROLS.replace('presses=0','rows=["Ferns","Parcel","Post"];base=0;WORD="Delete"').replace("if name=='act':presses+=1","""if name=='act':
            at=int(m['params']['arguments']['steps'][0]['click'][1:]);rows.pop((at-base)//2);base+=10""").replace(
        "'# window \"Planner\"\\ne1 Button \"Next\"\\ne2 StaticText \"Page '+' '.join(words[int(c)] for c in str(presses))+'\"'",
        "'# window \"Planner\"\\n'+'\\n'.join('e%d Heading \"%s\"\\ne%d Button \"%s\"'%(base+2*i,n,base+2*i+1,WORD) for i,n in enumerate(rows))")
    def test_two_buttons_alike_are_one_question_and_asked_once(self):
        end=self.ask('throw out the junk',[dict(do=[('click','e1 Delete',''),('click','e3 Delete',''),('done','','Threw out both.')]),dict(do=[('click','e11 Delete, Parcel',''),('done','','Threw out both.')])],COMPLETE,controls=self.ALIKE)
        self.assertEqual(self.questions(),['Delete “Ferns” and “Parcel” in Planner?']);self.assertEqual(sum(bool(e.get('mutating')) for e in self.seen),2);self.assertEqual(end['outcome'],'verified')
        self.assertEqual(len(self.vetted[0]),2)
    def test_a_word_they_used_never_picks_the_button(self):
        out=self.ALIKE.replace('WORD="Delete"','WORD="Sign out"')
        # They named Parcel because it is theirs. Somebody who reads the sentence decides, and here agrees with the first choice.
        self.ask('i only have the parcel and the post, get it off',[dict(do=[('click','e1 Sign out',''),('done','','Signed it out.')])],COMPLETE,controls=out)
        self.assertEqual(self.questions(),[]);self.assertIn('Ferns',self.vetted[0][0]);self.assertEqual(sum(bool(e.get('mutating')) for e in self.seen),1)
        self.ask('i only have the parcel and the post, get it off',[dict(do=[('click','e3 Sign out',''),('done','','Signed it out.')]),dict(do=[('click','e1 Sign out, Ferns',''),('done','','Signed it out.')])],COMPLETE,controls=out,keep=['Parcel'])
        self.assertEqual(sum(bool(e.get('mutating')) for e in self.seen),1);self.assertEqual(len(self.vetted),2)
    def test_sliding_usage_window_is_resumable(self):
        end=self.ask('turn the page',[dict(error="You've hit your 5-hour limit")])
        self.assertTrue(end.get('limit'))
    def test_repeated_unsupported_claim_is_not_an_answer(self):
        end=self.ask('open the project',[dict(do=[('say','','I opened the project.')])])
        self.assertEqual(end['outcome'],'partial')
        self.assertNotIn('I opened',end['done'])
    def test_existing_status_can_end_the_request_without_a_click(self):
        end=self.ask('go to page zero',[dict(do=[('already','Page zero','Already on page zero.')])])
        self.assertEqual(end['outcome'],'observed')
        self.assertFalse(any(e.get('accessID') for e in self.seen))
    def test_permanent_blocker_stops_before_a_third_attempt(self):
        controls=CONTROLS.replace('Button "Next"','Button "Reconnect"').replace('words[int(c)]','c')
        # The counter changes after each click. The third attempt switches to
        # a shortcut and queues a fourth click behind it.
        plan=dict(do=[('click','e1',''),('look','','')])
        end=self.ask('Get the scanner connected',[plan,plan,dict(do=[
            ('key','','cmd+r'),('click','e1',''),('done','','Connected.')])],controls=controls)
        self.assertEqual(end['outcome'],'partial')
        self.assertEqual(sum(bool(e.get('mutating')) for e in self.seen),2)
        self.assertIn('twice',end['done'])
    def test_a_search_answers_without_touching_the_mac(self):
        # Longer than the wait for a first word, so a search must not count as silence.
        end=self.ask('find me a quiet walk near a station',[dict(search=4.6,do=[('say','','Try Fern Track, 40 minutes.')])])
        self.assertEqual((end['outcome'],end['done']),('answer','Try Fern Track, 40 minutes.'))
        self.assertIn('Searching the web',self.statuses());self.assertNotIn('Asking again',self.statuses())
        self.assertEqual(self.turns,['lane'])
    def test_an_answer_read_from_pages_is_an_answer(self):
        end=self.ask('what does the plan say?',[dict(do=[('click','e1',''),('look','','')]),dict(do=[('say','','It says to leave at nine.')])])
        self.assertEqual((end['outcome'],end['done']),('answer','It says to leave at nine.'))
    def test_finished_work_reported_in_words_is_checked_not_doubted(self):
        steps=[dict(do=[('click','e1',''),('look','','')]),dict(do=[('say','','The plan is on page two.')])]
        end=self.ask('turn to page two of the plan',steps,COMPLETE)
        self.assertEqual((end['outcome'],end['done']),('verified','The plan is on page two.'))
        end=self.ask('turn to page two of the plan',steps)
        self.assertEqual((end['outcome'],end['done']),('partial','The plan is on page two.\n\nNot confirmed: The train times.'))
    def test_long_work_stays_on_the_lane_while_it_moves(self):
        rounds=[dict(do=[('click','e1',''),('look','','')])]*(live.Live.ROUNDS+12)
        end=self.ask('go through every page',rounds+[dict(do=[('click','e1',''),('done','Page three seven','Reached the last page.')])])
        self.assertEqual(end['outcome'],'verified');self.assertNotIn('full',self.turns);self.assertEqual(self.turns.count('lane'),live.Live.ROUNDS+13)
    def test_a_service_that_goes_quiet_is_not_waited_for_for_ever(self):
        end=self.ask('turn the page',[dict(mute=True)]);self.assertEqual(end['outcome'],'partial');self.assertIn('stopped answering',end['done']);self.assertIn('Nothing was changed',end['done'])
        end=self.ask('turn the page',[dict(do=[('click','e1',''),('look','','')]),dict(mute=True)]);self.assertIn('already done',end['done'])
    def test_a_spent_allowance_keeps_the_request(self):
        end=self.ask('go through every page',[dict(error='Your workspace is out of credits. Add credits to continue.')])
        self.assertTrue(end['failed'] and end['limit']);self.assertIn('It comes back ',end['done']);self.assertIn('I saved this request',end['done']);self.assertNotIn('limit',end['done'])
        w=lambda left,used=100:dict(usedPercent=used,resetsAt=NOW+left);NOW=time.mktime((2026,12,25,0,25,0,0,0,-1))
        self.assertEqual([agent.comes_back(dict(primary=w(960),secondary=w(9e5,73)),NOW),agent.comes_back(dict(primary=w(960),secondary=w(2*86400+75000)),NOW),agent.comes_back(dict(primary=w(960,9)),NOW),agent.comes_back(None,NOW)],['at 12:41 am','on Sunday at 9:15 pm','',''])
        self.assertEqual(agent.comes_back(dict(primary=w(960),rateLimitReachedType='workspace_member_credits_depleted'),NOW),'')
        for fault in ("You've hit your 5-hour limit · resets 2:50pm (Australia/Sydney) · out of usage credits",'Workspace member credits depleted'):
            end=self.ask('go through every page',[dict(error=fault)])
            self.assertTrue(end['limit']);self.assertIn('I saved this request',end['done'])
        end=self.ask('go through every page',[dict(error='Something else broke.')])
        self.assertTrue(end['failed']);self.assertNotIn('limit',end);self.assertEqual(end['done'],'Something else broke.')
    SIGNED_IN={'claude':'import json,sys;print(json.dumps(dict(loggedIn=sys.argv[1:]==["auth","status"])))'}
    def test_an_ai_that_works_is_offered_when_the_chosen_one_cant_go_on(self):
        for fault,unusable in (('Your workspace is out of credits. Add credits to continue.',False),('The model `gpt-6-luna` does not exist or you do not have access to it.',True),("The 'gpt-6-luna' model is not supported when using Codex with a ChatGPT account.",True)):
            end=self.ask('go through every page',[dict(error=fault)],also=self.SIGNED_IN)
            self.assertEqual((end.get('offer'),bool(end.get('unusable')),end['limit']),('Claude',unusable,True));self.assertIn('press Use Claude',end['done']);self.assertIn('I saved this request',end['done']);self.assertNotIn('gpt',end['done'])
            # One that isn't signed in works no better, so it isn't offered.
            end=self.ask('go through every page',[dict(error=fault)],also={'claude':'print("{\\"loggedIn\\": false}")'})
            self.assertFalse(end.get('offer'));self.assertNotIn('Use Claude',end['done'])
    def test_controls_that_die_or_never_start_are_said_plainly(self):
        end=self.ask('turn the page',[dict(do=[('click','e1',''),('look','','')])],controls=CONTROLS.replace("if name=='act':presses+=1","if name=='act':sys.exit(1)"))
        self.assertIn('stopped, so this may be only partly done',end.get('error') or end.get('done'))
        for gone in ('import sys;sys.exit(1)',):
            end=self.ask('turn the page',[dict(do=[('done','','Turned it.')])],controls=gone)
            self.assertEqual(end['outcome'],'blocked');self.assertIn('can’t use the apps on this Mac',end['done']);self.assertIn('Nothing was done',end['done'])
    def test_talk_meant_for_someone_else_ends_quietly(self):
        end=self.ask('yeah ben',[dict(do=[('skip','','')])],voice=True)
        self.assertEqual((end['outcome'],end['done']),('ignored',''))
        end=self.ask('yeah ben',[dict(do=[('skip','','')]),dict(do=[('say','','Hello.')])])
        self.assertNotEqual(end['outcome'],'ignored')

class Settling(unittest.TestCase):
    def test_a_fault_never_sends_it_into_the_app_in_front(self):
        def said(fault,verb='say'):
            l=live.Live('Folio');l.checked=fault=='tell';l.mends=fault=='mend';l.begin();l.accept(dict(verb=verb,on='',text='Restart the router.'));l.finish();return l.judge()
        self.assertEqual(said('tell'),('finish',dict(outcome='answer',done='Restart the router.')))
        for verb in ('say','ask'):
            kind,told=said('mend',verb);told=told['note'];self.assertEqual(kind,'continue');self.assertIn('Leave the app in front alone',told);self.assertNotIn('activity shown in front',told)
        self.assertIn('activity shown in front',said('')[1]['note'])
    def test_a_right_question_reaches_them(self):
        rows='# window "Rota"\ne1 WebArea "Rota"\ne2 Row[r2] "Wedding: Tolley and Marsh | Altos 2"\ne3 Button "Change numbers"\ne4 Row[r3] "Wedding: Birtles and Crane | Altos 2"\ne5 Button "Send order"\n'
        def ask(said,view=rows,**state):
            l=live.Live('Rota',view);l.begin();vars(l).update(dict(acted=True)|state);l.accept(dict(verb='ask',on='',text=said));l.finish();return l,l.judge()
        both='There are two weddings with Altos 2: Tolley and Marsh, and Birtles and Crane. Which one should go to Altos 4?'
        self.assertEqual(ask(both.replace('Tolley','Wedding: Tolley').replace('Birtles','Wedding: Birtles'))[1],('finish',dict(outcome='ask',done=both.replace('Tolley','Wedding: Tolley').replace('Birtles','Wedding: Birtles'))))
        self.assertEqual(ask(both)[1][0],'finish')
        # Naming one of them, or nothing on the screen, is still worth a second look first.
        for said in ('Which wedding do you mean?','Should Tolley and Marsh go to Altos 4?'):self.assertEqual(ask(said)[1][0],'continue',said)
        short='The list has no fitted sheet. The nearest is a flat sheet (£4.60). Shall I add that and send the order?'
        self.assertEqual(ask(short)[1][0],'finish')
        # Not before the rest of a list that is cut short was looked through.
        l,(kind,told)=ask(short,rows+'e6 StaticText = "Showing 6 of 18. Type to find the rest."\ne7 TextField "Find an item"');self.assertEqual(kind,'continue');self.assertIn('Find an item',told['note'])
        l.begin();l.accept(dict(verb='ask',on='',text=short));l.finish();self.assertEqual(l.judge()[0],'finish')
        self.assertIn('press its control now',ask('Please confirm, should I send the order?')[1][1]['note'])
        for said in ('Please confirm, which account should I use, Alice or Brian?','Before I send it, which one do you want?'):self.assertNotIn('press its control now',str(ask(said,risky=True)[1][1]),said)
        # Only the go-ahead is wanted, whatever else has a “which” in it.
        kind,told=ask('Should I change the payment from the card ending 4417, which is charged now, to the room bill, and then place the order?')[1];self.assertEqual(kind,'continue');self.assertIn('press its control now',told['note'])
    def test_what_was_set_on_each_page_is_shown_to_the_reader(self):
        home='# window "Contacts"\ne1 Heading "Contacts"\ne2 Button "Ada"\ne3 Button "Ben"\n';page=lambda n,v:f'# window "Contacts"\ne1 Heading "{n}"\ne5 TextField "Mobile" = "{v}"\ne6 Button "Back"\n'
        l=live.Live('Contacts',home);l.view=l.before;l.begin()
        def act(steps,text):l.record('act',dict(steps=steps),True,text)
        act([dict(click='e2')],page('Ada','1'));act([dict(set='e5',value='2')],page('Ada','2'));act([dict(click='e6')],home)
        act([dict(click='e3')],page('Ben','7'));act([dict(set='e5',value='8'),dict(click='e6')],home)
        self.assertIn('"2"',l.worked['Ada']['stood']);self.assertEqual(l.worked['Ada']['then'],[]);self.assertIn('to "8"',l.worked['Ben']['then'][0]);self.assertEqual(list(l.worked),['Ada','Ben'])
        asked=live.witness.question('ada to 2 and ben to 8','Done.',home,home,worked=l.worked);self.assertIn('"page": "Ada"',asked);self.assertIn('"page": "Ben"',asked)
        self.assertNotIn('"pages_worked_on"',live.witness.question('x','Done.',home,page('Ada','2'),worked=dict(Ada=l.worked['Ada'])))
    def test_typed_words_are_held_to_as_spoken_ones_are(self):
        self.assertIn("help.summary",live.kit.load())
        broken='e13 StaticText "The media could not be played."\ne14 Button "Reload"'
        def end(words,said,view,voice=False,verb='done',**state):
            l=live.Live('Folio','# window "Show"\n'+broken);l.begin()
            if voice:l.hear(words)
            else:l.typed=words
            vars(l).update(dict(acted=True,view='# window "Show"\n'+view)|state);l.accept(dict(verb=verb,on='',text=said));l.finish();return l.judge()
        for voice in (False,True):
            kind,told=end('write down what you found so i can send it to my daughter','The router is off.','',voice,'say',acted=False,checked=True)
            self.assertEqual(kind,'continue');self.assertIn('help.summary',told['note'])
        kind,told=end('no sound','The speakers are muted. Should I unmute them?','',verb='say',acted=False,mends=True);self.assertEqual(kind,'continue');self.assertIn('without asking',told['note'])
    def test_the_agents_own_words_survive_the_check(self):
        self.assertEqual(agent.settle(dict(outcome='retry',done='No dates.',reply='Wrote the plan.')),dict(outcome='partial',done='Wrote the plan.\n\nNot finished: No dates.'))
        # As someone once saw it: what to do next, written to Flick, under a video that wouldn't play.
        note='Check the account and try the available Reload control; ask if the intended account is uncertain.'
        said='The video didn’t play: X reports “The media could not be played.”'
        self.assertEqual(agent.settle(dict(outcome='retry',done=note,reply=said)),dict(outcome='partial',done=said))
        self.assertEqual(agent.settle(dict(outcome='retry',done=note,reply='Reloaded the page.'))['done'],'Reloaded the page.\n\n'+agent.UNSURE)
        self.assertEqual(agent.settle(dict(outcome='retry',done='The video is not shown playing.',reply='This broadcast has ended.'))['done'],'This broadcast has ended.')
        self.assertEqual(agent.settle(dict(outcome='partial',done='',reply='Wrote the plan.'))['done'],'Wrote the plan.\n\n'+agent.UNSURE)
        self.assertEqual(agent.settle(dict(outcome='partial',done='',reply='It is 11 km.'),question=True),dict(outcome='answer',done='It is 11 km.'))
        for kept in (dict(outcome='verified',done='Saved.'),dict(outcome='partial',done='Half done.'),dict(outcome='blocked',done='Locked.')):self.assertEqual(agent.settle(kept),kept)

if __name__=='__main__':unittest.main()
