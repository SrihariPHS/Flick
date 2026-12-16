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
    def test_claim_or_stale_observation_cannot_verify(self):
        self.assertEqual(self.assess()['outcome'],'partial')
        self.trace.write_text('{"observation":true}\n{"observation":false}\n')
        self.assertEqual(self.assess()['outcome'],'partial')
    def test_blocked_and_protected_do_not_retry(self):
        for risk in ['protected','uncertain']:
            self.assertFalse(agent.retry_allowed(dict(risk=risk),dict(outcome='retry'),0,False,False))
        for state in ['ask','blocked','partial','verified']:
            self.assertFalse(agent.retry_allowed(self.plan,dict(outcome=state),0,False,False))
    @patch('agent.decide')
    def test_judge_only_receives_observed_state_and_request(self,judge):
        self.trace.write_text('{"observation":true,"text":"Sort: Ascending"}\n')
        judge.return_value=dict(verdict='incomplete',remaining='Descending sort is not active')
        result=self.assess()
        self.assertNotIn('All sorted',str(judge.call_args))
        self.assertTrue(agent.retry_allowed(self.plan,result,0,False,False))
        self.assertFalse(agent.retry_allowed(self.plan,result,6,False,False))
        self.assertFalse(agent.retry_allowed(self.plan,result,0,True,False))
        self.assertFalse(agent.retry_allowed(self.plan,result,0,False,True))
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
