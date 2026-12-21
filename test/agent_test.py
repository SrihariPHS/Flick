import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
import agent

class EvidenceTests(unittest.TestCase):
    def setUp(self):
        folder=tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.trace=Path(folder.name)/'trace'
        self.plan=dict(route='computer',risk='reversible',goal='Sort descending')
    def assess(self):
        return agent.assess({},False,self.plan,'Reverse the order',dict(outcome='done',done='All sorted.'),self.trace)
    @patch("agent.decide",return_value=dict(verdict="boundary",method="",remaining=""))
    def test_claim_or_stale_observation_cannot_verify(self,judge):
        self.assertEqual(self.assess()['outcome'],'partial')
        self.trace.write_text('{"observation":true}\n{"observation":false}\n')
        self.assertEqual(self.assess()['outcome'],'partial')
    def test_blocked_and_protected_do_not_retry(self):
        for risk in ['protected','uncertain']:
            self.assertFalse(agent.retry_allowed(dict(risk=risk),dict(outcome='retry'),False,False))
        for state in ['ask','blocked','partial','verified']:
            self.assertFalse(agent.retry_allowed(self.plan,dict(outcome=state),False,False))
    @patch('agent.decide')
    def test_judge_only_receives_observed_state_and_request(self,judge):
        self.trace.write_text('{"observation":true,"text":"Sort: Ascending"}\n')
        judge.return_value=dict(verdict='incomplete',remaining='Descending sort is not active')
        result=self.assess()
        self.assertNotIn('All sorted',str(judge.call_args))
        self.assertTrue(agent.retry_allowed(self.plan,result,False,False))
        self.assertFalse(agent.retry_allowed(self.plan,result,True,False))
        self.assertFalse(agent.retry_allowed(self.plan,result,False,True))
        self.trace.write_text('{"observation":true,"text":"Sort: Descending"}\n')
        judge.return_value=dict(verdict='complete',evidence='Descending is selected',method='')
        self.assertEqual(self.assess()['outcome'],'verified')
    def test_native_routes_are_gated(self):
        for route in ('windows','ink','preference'):
            plan=dict(self.plan,route=route)
            for key in ('context','review','background','image','recovery'):
                self.assertEqual(agent.route(dict(direct=True,canDraw=True,**{key:True}),plan),'computer')
            self.assertEqual(agent.route(dict(direct=True,canDraw=True),plan),route)
        for route in ('windows','ink'):
            self.assertEqual(agent.route({},dict(self.plan,route=route)),'computer')

    @patch('agent.decide',side_effect=ValueError('bad output'))
    def test_failed_interpretation_never_dispatches(self,decide):
        q=dict(text='Change the layout',direct=True,canDraw=True)
        plan=agent.understand({},q)
        self.assertEqual(decide.call_count,2)
        self.assertEqual(agent.route(q,plan),'unresolved')
    @patch('agent.decide')
    def test_retry_only_interpretation(self,decide):
        decide.side_effect=[ValueError(),self.plan]
        self.assertEqual(agent.understand({},dict(text='sort')),self.plan)
        self.assertEqual(decide.call_count,2)

    def test_recovery_tracks_progress_and_rejects_repeated_route(self):
        r=agent.Recovery()
        for count in range(4):
            self.trace.write_text(json.dumps(dict(tool='state',observation=True,text=str(count))))
            issue=dict(outcome='retry',done='Items missing',alternative='Use keyboard')
            self.assertTrue(r.allow(self.plan,issue,self.trace,False,False))
        self.assertFalse(r.allow(self.plan,issue,self.trace,False,False))

    @patch('agent.decide')
    def test_long_job_continues_until_stalled_then_inspects_once(self,judge):
        r=agent.Recovery()
        flag=str(self.trace)+'.flag'
        for i in range(101):
            self.trace.write_text(json.dumps(dict(tool='act',observation=True,text=f'# change section {i} visible')))
            judge.return_value=dict(verdict='incomplete',remaining=f'Check section {i+1}')
            result=r.evaluate({},False,{},self.plan,dict(outcome='done',done='Checked'),'Check sections',self.trace)
            self.assertTrue(r.allow(self.plan,result,self.trace,False,False))
            r.configure(flag,self.trace)
            self.assertFalse(Path(flag+'.review').exists())
        self.assertLessEqual(len(r.history),6)
        self.assertLessEqual(len(r.tried),32)
        self.trace.write_text(json.dumps(dict(tool='act',observation=True,text='# change section 100 visible')))
        self.assertTrue(r.allow(self.plan,result,self.trace,False,False))
        r.configure(flag,self.trace)
        self.assertTrue(Path(flag+'.review').exists())
        self.assertFalse(r.allow(self.plan,result,self.trace,False,False))
        judge.return_value=dict(verdict='complete',evidence='All visible',method='')
        def check():
            return r.evaluate({},False,{},self.plan,dict(outcome='done',done='Checked'),'Check sections',self.trace)
        self.assertEqual(check()['outcome'],'partial')
        with self.trace.open('a') as f:
            f.write('\n'+json.dumps(dict(tool='state',observation=True,text='All visible')))
        self.assertEqual(check()['outcome'],'verified')

    def test_shared_windows_mac_progress_and_stalls(self):
        cases=Path(__file__).resolve().parents[1]/'Windows/ci/recovery.json'
        for case in json.loads(cases.read_text()):
            r=agent.Recovery()
            for view,method,expected in case:
                self.trace.write_text(json.dumps(dict(tool='state',observation=True,text=view)))
                issue=dict(outcome='retry',done=method)
                self.assertEqual(r.allow(self.plan,issue,self.trace,False,False),expected)

    def test_long_history_keeps_earlier_actions_and_latest_view(self):
        events=[dict(tool='act',observation=True,text=str(i)+'x'*11000) for i in range(101)]
        kept=agent.evidence(events)
        self.assertTrue(kept[0]['historical'])
        self.assertTrue(kept[0]['text'].startswith('0x'))
        self.assertEqual(kept[-1],events[-1])
        self.assertLessEqual(sum(len(e['text']) for e in kept),16010)

    def test_failed_read_and_uncertain_write_are_distinct(self):
        for tool,expected in [('state',True),('act',False),('open',False)]:
            self.plan['risk']='reversible'
            self.trace.write_text(json.dumps(dict(tool=tool,failed=True,observation=False)))
            result=self.assess()
            self.assertEqual(agent.Recovery().allow(self.plan,result,self.trace,False,False),expected)

    def test_post_action_recovery_only_allows_one_inspection(self):
        self.trace.write_text(json.dumps(dict(tool='act',failed=False,observation=False)))
        recovery=agent.Recovery()
        result=self.assess()
        self.assertTrue(recovery.allow(self.plan,result,self.trace,False,False))
        self.assertTrue(recovery.inspect)
        self.assertFalse(recovery.allow(self.plan,result,self.trace,False,False))

    @patch('agent.decide',side_effect=AssertionError('Unnecessary model call'))
    def test_direct_proposal_and_quoted_observation(self,decide):
        data={k:'' for k in agent.TURN['properties']}
        data.update(route='preference',basis='explicit',choice='Open my journal in Safari',
                    risk='reversible',placement='none',result='done')
        q=dict(text='Save that as my journal')
        plan,result=agent.resolve(json.dumps(data),q,self.trace)
        self.assertEqual(result['outcome'],'planned')
        for change in ['review','background','context','recovery']:
            _,result=agent.resolve(json.dumps(data),dict(q,**{change:True}),self.trace)
            self.assertNotEqual(result['outcome'],'planned')
        self.trace.write_text(json.dumps(dict(tool='state',observation=True,text='Window title: Garden diary')))
        plan,result=agent.resolve(json.dumps(data),q,self.trace)
        self.assertNotEqual(result['outcome'],'planned')
        result.update(quote='Garden diary',done='Garden diary is visible.')
        self.assertEqual(agent.assess({},False,plan,'What title?',result,self.trace)['outcome'],'observed')

    def test_invalid_metadata_cannot_dispatch(self):
        for raw in ['{}','null','{"route":"windows"}','No structured response']:
            plan,result=agent.resolve(raw,dict(text='Try again'),self.trace)
            self.assertEqual(plan['risk'],'uncertain')
            self.assertEqual(result['outcome'],'partial')

    def test_voice_correction_preserves_answer_without_authorizing_native_actions(self):
        data={k:'' for k in agent.TURN['properties']}
        data.update(route='answer',basis='none',risk='reversible',placement='none',result='done',reply='Buenos días')
        q=dict(text='Translate this',voice=True)
        plan,result=agent.resolve(json.dumps(data),q,self.trace,steered=True)
        self.assertEqual(result['outcome'],'reply')
        self.assertEqual(plan['risk'],'uncertain')
        for route in ['preference','windows','computer']:
            data['route']=route
            plan,result=agent.resolve(json.dumps(data),q,self.trace,steered=True)
            self.assertEqual(plan['route'],'computer')
            self.assertNotIn(result['outcome'],['planned','reply'])
        self.trace.write_text('{"tool":"act","observation":false}\n')
        data['route']='answer'
        plan,result=agent.resolve(json.dumps(data),q,self.trace,steered=True)
        self.assertNotEqual(result['outcome'],'reply')

    @patch('agent.decide')
    def test_handoff_audits_unfinished_goals_even_without_a_tool_call(self,judge):
        judge.return_value=dict(verdict='recover',remaining='Sort not changed',method='Inspect the View menu')
        recovery=agent.Recovery()
        for state in ('ask','blocked','partial','done'):
            result=agent.assess({},False,self.plan,'Sort descending',dict(outcome=state,done='Please sort it yourself'),self.trace)
            self.assertEqual(result['outcome'],'retry')
            self.assertEqual(recovery.allow(self.plan,result,self.trace,False,False),state=='ask')
        self.assertEqual(judge.call_count,4)

    @patch('agent.decide')
    def test_distinguish_preparation_from_actual_authorization(self,judge):
        plan=dict(self.plan,risk='protected')
        self.trace.write_text(json.dumps(dict(tool='state',observation=True,text='Invoice list')))
        judge.return_value=dict(verdict='prepare',remaining='Select invoice',method='Inspect its row')
        answer=dict(outcome='ask',done='Select it for me')
        result=agent.assess({},False,plan,'Prepare invoice for sending',answer,self.trace)
        recovery=agent.Recovery()
        self.assertTrue(recovery.allow(plan,result,self.trace,False,False))
        self.assertTrue(recovery.prepare)
        flag=str(self.trace)+'.turn'
        recovery.configure(flag,self.trace)
        self.assertTrue(Path(flag+'.prepare').is_file())
        judge.return_value=dict(verdict='boundary',remaining='Confirm sending',method='')
        self.assertEqual(agent.assess({},False,plan,'Prepare invoice',answer,self.trace),answer)
        plan['noRecovery']='true'
        judge.reset_mock()
        self.assertEqual(agent.assess({},False,plan,'Prepare invoice',answer,self.trace),answer)
        judge.assert_not_called()

    @patch('agent.decide')
    def test_observation_can_reopen_safe_work_without_repeating_the_previous_click(self,judge):
        goal='Open the mixer and show the input meters'
        request=dict(text=goal)
        r=agent.Recovery()
        flag=str(self.trace)+'.flag'
        self.trace.write_text(json.dumps(dict(tool='act',observation=False)))
        plan=dict(self.plan,goal=goal)
        result=r.evaluate({},False,request,plan,dict(outcome='done',done='Opened mixer'),goal,self.trace)
        self.assertTrue(r.allow(plan,result,self.trace,False,False))
        r.configure(flag,self.trace)
        self.assertTrue(Path(flag+'.review').exists())
        with self.trace.open('a') as f:
            f.write('\n'+json.dumps(dict(tool='state',observation=True,text='Mixer visible. Input meters off.')))
        judge.return_value=dict(verdict='incomplete',remaining='Meters are off')
        request['recovering']=True
        plan=dict(self.plan,goal='Open mixer')
        result=r.evaluate({},False,request,plan,dict(outcome='done',done='Mixer visible'),goal,self.trace)
        self.assertTrue(r.allow(plan,result,self.trace,False,False))
        r.configure(flag,self.trace)
        self.assertFalse(Path(flag+'.review').exists())
        self.assertEqual(plan['goal'],goal)
        self.assertIn(goal,r.prompt(goal,result))
        self.trace.write_text(json.dumps(dict(tool='state',observation=True,text='Mixer visible. Input meters on.')))
        judge.return_value=dict(verdict='complete',evidence='Mixer and meters visible',method='')
        result=r.evaluate({},False,request,plan,dict(outcome='done',done='Done'),goal,self.trace)
        self.assertEqual(result['outcome'],'verified')
        self.assertFalse(r.allow(plan,result,self.trace,False,False))

    @patch('agent.decide',side_effect=AssertionError('Must respect denial'))
    def test_denial_and_review_prevent_recovery(self,judge):
        for key in ('review','denied','background'):
            plan=self.plan.copy()
            r=agent.Recovery()
            result=r.evaluate({},False,{key:True},plan,dict(outcome='blocked',done='Permission required'),'Show mixer',self.trace)
            self.assertEqual(result['outcome'],'blocked')
            self.assertFalse(r.allow(plan,result,self.trace,False,False))

class TaskSwitchTests(unittest.TestCase):
    def request(self,text):
        return agent.scope_request(dict(utterance=text,text=text+'\nLocal app activity since the last request (context only, do not repeat): Old Editor',
            applications={'old editor':'test.old','safari':'com.apple.Safari','studio':'test.studio',
                          'tempo studio':'test.tempo','ts':'test.tempo'},focus='Old Editor',canDraw=True,
            history='User: Expand the timeline in Tempo Studio.\nUser update: Keep the ruler visible.\nUser: Sort entries in Old Editor.\nAssistant: Pick a row.',
            activity={'goal':'Sort entries in Old Editor','remaining':'Select a row'}))

    def test_pointed_navigation_prefix(self):
        def plan(text,title='# window "Music - YouTube"',**kw):
            return agent.navigation_prefix(dict(utterance=text,focus="Safari",direct=True,targetNames=['whatsapp'],**kw),dict(text=title))
        full="Zoom out of this window, your YouTube window, don’t make it full screen, and then open WhatsApp and then open WhatsApp, open it to this chat in WhatsApp."
        self.assertEqual(plan(full),[('step',{'key':'cmd+-'}),('app','whatsapp')])
        self.assertEqual(plan("open this chat in WhatsApp"),[('app','whatsapp')])
        self.assertFalse(plan(full,'# window "Inbox"'))
        self.assertFalse(plan(full,background=True))
        self.assertFalse(plan(full,review=True))
        for text in ["don't open this chat in WhatsApp","open this chat in WhatsApp if safe","open WhatsApp to this chat and send hello","zoom out of this window then don't open WhatsApp to this chat"]:
            self.assertFalse(plan(text),text)

    def test_only_unique_chat_cells(self):
        read='# window "WhatsApp"\ne5 Heading "Chats"\ne6 Cell[r1,c1] "Harbour Club"'
        point='Selected text in Safari: "Harbour Club"'
        self.assertEqual(agent.direct_chat(point,read),('e6','Harbour Club'))
        self.assertFalse(agent.chat_opened('Harbour Club',read))
        self.assertTrue(agent.chat_opened('Harbour Club',read+'\ne9 Heading "Harbour Club"'))
        self.assertIsNone(agent.direct_chat(point,read+'\ne8 Cell[r2,c1] "Harbour Club"'))
        self.assertIsNone(agent.direct_chat(point,read+' (disabled)'))
        self.assertIsNone(agent.direct_chat(point,read.replace('Cell[r1,c1]','Button')))
        self.assertIsNone(agent.direct_chat(point+'\nSelected text in Safari: "River Club"',read))

    def test_common_words_need_an_app_cue(self):
        index={'whatsapp':'w','messages':'m','notes':'n','photos':'p'}
        self.assertEqual(agent.explicit_targets('read my WhatsApp messages and photos',index),{'w':'whatsapp'})
        self.assertEqual(agent.explicit_targets('open Messages and then open Notes',index),{'m':'messages','n':'notes'})
        self.assertEqual(agent.explicit_targets('copy photos from WhatsApp into Notes',index),{'w':'whatsapp','n':'notes'})
        self.assertFalse(agent.explicit_targets('read the last three messages',index))

    def test_source_survives_a_named_destination(self):
        def scope(text,**kw):
            return agent.scope_request(dict(text=text,focus='Safari',direct=True,
                applications={'whatsapp':'net.whatsapp','zoom':'us.zoom'},**kw))
        q=scope("Zoom out of this window, don't make it full screen, then open WhatsApp to this chat")
        self.assertEqual(q['focus'],'Safari')
        self.assertEqual(set(q['allowedApps']),{'safari','whatsapp','net.whatsapp'})
        self.assertEqual(q['targetNames'],['whatsapp'])
        self.assertTrue(agent.screen_reference(q))
        self.assertEqual(scope('Open this chat in WhatsApp')['focus'],'Safari')
        self.assertEqual(scope('Open WhatsApp')['focus'],'')
        self.assertEqual(scope('Open this chat in WhatsApp',review=True)['focus'],'')
        self.assertEqual(scope('Open Zoom')['targetNames'],['zoom'])

    def test_named_app_without_matching_goal(self):
        q=self.request('do this safari task asap')
        self.assertEqual(q['allowedApps'],['com.apple.safari','safari'])
        self.assertFalse(q['canDraw'])
        self.assertFalse(q['history'] or q['focus'] or q.get('activity'))
        self.assertNotIn('Old Editor',agent.objective(q))
        self.assertNotIn('applications',q)

    def test_verifier_and_model_share_relevant_goal_and_correction(self):
        q=self.request('Finish that Tempo Studio task')
        self.assertEqual(set(q['allowedApps']),{'tempo studio','ts','test.tempo'})
        for text in (q['history'],agent.objective(q)):
            self.assertIn('Expand the timeline',text)
            self.assertIn('Keep the ruler',text)
            self.assertNotIn('Old Editor',text)

    def test_cross_app_request_and_neutral_followup(self):
        q=self.request('Compare Tempo Studio and Safari')
        self.assertEqual(set(q['targetNames']),{'tempo studio','safari'})
        for text in ['Other way round','safariland']:
            q=self.request(text)
            self.assertNotIn('allowedApps',q)
            self.assertIn('Sort entries',q['activity']['goal'])

    def test_wrong_native_window_proposal(self):
        q=self.request('Show Safari')
        plan=dict(route='windows',first='Old Editor',second='')
        result=agent.constrain_proposal(plan,dict(outcome='planned'),q)
        self.assertEqual(plan['route'],'computer')
        self.assertNotEqual(result['outcome'],'planned')

class ContextBudgetTests(unittest.TestCase):
    def test_pending_turn_survives_compaction(self):
        goal='g'*2300
        history='User: Original\nAssistant: '+'x'*5500+'\nUser: '+goal+'\nUser update: Keep this constraint\nAssistant (ask): Proceed?'
        q=agent.compact(dict(text='yes',history=history,focus='A',direct=True,
            activity=dict(goal=goal,remaining='Proceed?',outcome='ask',focus='A',lastResult='Proceed?')))
        self.assertIn(goal,q['history'])
        self.assertIn('Keep this constraint',q['history'])
        self.assertIn('Proceed?',q['history'])
        self.assertNotIn('x'*100,q['history'])
        self.assertTrue(agent.screen_reference(q))
        self.assertFalse(agent.screen_reference(dict(q,focus='B')))
        self.assertIn(goal,agent.objective(q))

    def test_speculative_reads_respect_boundaries(self):
        request=dict(text='this',direct=True,focus='Current')
        for key in ('review','background','image','context','canDraw','recovery'):
            self.assertFalse(agent.screen_reference(dict(request,**{key:True})))
        self.assertFalse(agent.screen_reference(dict(request,direct=False)))
        self.assertFalse(agent.screen_reference(dict(request,focus='')))

    def test_replies_must_rest_on_something_that_happened(self):
        with tempfile.TemporaryDirectory() as folder:
            trace=Path(folder)/'trace'
            def gap(outcome,done='What?',quote='',route='computer',**extra):
                q=dict(dict(text='sort that out',direct=True,focus='Current'),**extra)
                return agent.unfounded(q,dict(route=route,risk='uncertain'),dict(outcome=outcome,done=done,quote=quote),trace)
            # Nothing was read or done.
            self.assertEqual(gap('ask'),'look')
            self.assertEqual(gap('done','Closed the window.','Harbour',initial='Harbour'),'look')
            self.assertEqual(gap('partial','I will inspect it first.'),'look')
            self.assertEqual(gap('ask',initial='Harbour'),'decide')
            self.assertIsNone(gap('ask',initial='Harbour',nudged=['decide']))
            self.assertIsNone(gap('done','It says Total 41','Total 41',initial='Sheet Total 41'))
            self.assertIsNone(gap('done','250','',route='answer'))
            for key in ('denied','review','background','context','image','recovery','recovering'):
                self.assertIsNone(gap('ask',**{key:True}))
            self.assertIsNone(gap('ask',direct=False))
            self.assertEqual(gap('ask',nudged=['look']),'decide')
            # Only reads ran, yet the reply claims an action.
            trace.write_text(json.dumps(dict(tool='state',observation=True,text='Meadow')))
            self.assertEqual(gap('done','Deleted Meadow.','Meadow'),'act')
            self.assertIsNone(gap('done','There are two items.'))
            self.assertEqual(gap('ask'),'decide')
            trace.write_text(json.dumps(dict(tool='act',observation=True,text='Index')))
            self.assertIsNone(gap('done','Deleted Meadow.'))

    @patch('agent.decide',return_value=dict(verdict='incomplete',evidence='',remaining='Unsure',method=''))
    def test_recovery_remembers_changes_already_made(self,judge):
        with tempfile.TemporaryDirectory() as folder:
            trace=Path(folder)/'trace'
            trace.write_text(json.dumps(dict(tool='act',observation=True,text='# change since the last read: 1 window closed\n# window "B"')))
            r=agent.Recovery();plan=dict(route='computer',risk='reversible',goal='Close it',remaining='')
            result=r.evaluate({},False,dict(text='close it'),plan,dict(outcome='done',done='Closed it.',quote='window "B"'),'close it',trace)
            judge.assert_called_once()
            self.assertIn('1 window closed',str(judge.call_args))
            self.assertIn('1 window closed',r.prompt('close it',result))
            r.configure(str(trace)+'.flag',trace)
            trace.write_text(json.dumps(dict(tool='state',observation=True,text='# window "B"')))
            r.evaluate({},False,dict(text='close it',recovering=True),plan,dict(outcome='done',done='Closed it.'),'close it',trace)
            self.assertEqual(len(r.changes),1)
            self.assertIn("'any_action_ran': True",str(judge.call_args))

    def test_evidence_budget_preserves_latest(self):
        final=dict(tool='act',observation=True,text='final'*2200)
        events=[dict(tool='state',observation=True,text='previous'*1500),final,final]
        kept=agent.evidence(events)
        self.assertEqual(kept[-1],final)
        self.assertEqual(len(kept),2)
        self.assertLess(sum(len(e['text']) for e in kept),16010)
