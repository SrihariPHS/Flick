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
        self.assertFalse(agent.retry_allowed(self.plan,result,2,False,False))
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
