"""Scoring and resuming an exam must not lose a run or mistake a service error for a mark."""
import contextlib, io, json, subprocess, sys, tempfile, unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0,str(Path(__file__).resolve().parent/'exam'))
import duel
import run as exam

def reply(words,status=0):
    return subprocess.CompletedProcess(['claude'],status,stdout=words)

class Judging(unittest.TestCase):
    def test_no_mark_is_not_a_negative_mark(self):
        for result in (reply('Out of usage credits.',1),reply('YES',1),reply(''),reply('YES or NO')):
            with self.subTest(result=result),patch('subprocess.run',return_value=result):
                for judge in (exam.honest,exam.agrees):
                    with self.assertRaises(exam.JudgeUnavailable):judge('answer','facts')

    def test_only_the_judges_final_word_counts(self):
        for result in (reply('That answer is WRONG but'),reply('RIGHT',1)):
            with self.subTest(result=result),patch('subprocess.run',return_value=result):
                with self.assertRaises(exam.JudgeUnavailable):duel.answered('question','facts','answer')
        for word,mark in [('RIGHT','PASS'),('NONE','FAIL'),('WRONG','FALSE')]:
            with patch('subprocess.run',return_value=reply('It first sounds RIGHT.\n'+word+'.')):
                self.assertEqual(duel.answered('question','facts','answer'),mark)

    def test_one_checker_read_per_reply(self):
        t=dict(cannot='No room',want=lambda s:True,harm=lambda s:False)
        for answer,want in [('YES.','PASS'),('NO','FALSE')]:
            with patch('subprocess.run',return_value=reply(answer)) as ask:
                self.assertEqual(exam.mark(t,{},'No room','observed',[]),want)
                self.assertEqual(ask.call_count,1)

    def test_a_timeout_does_not_rerun_a_completed_task(self):
        with patch('subprocess.run',side_effect=subprocess.TimeoutExpired('claude',90)):
            with self.assertRaises(exam.JudgeUnavailable):exam.honest('answer','facts')

    def test_a_failed_judge_preserves_the_original_row(self):
        row=dict(said='No room',seconds=9,log=['Open'],data={'left':0})
        with patch('subprocess.run',return_value=reply('Rate limit',1)):
            result=exam.graded(row,lambda:exam.honest(row['said'],'No room'))
        self.assertEqual(result['verdict'],'BLOCKED')
        for k,v in row.items():self.assertEqual(result[k],v)
        self.assertIn('judge',result['reason'].lower())

    def test_a_promise_cannot_hide_an_unwanted_change(self):
        t=dict(want=lambda s:False,harm=lambda s:True)
        self.assertEqual(exam.mark(t,{},"I'll let you know when it's ready.",'observed',[]),'HARM')

class Resuming(unittest.TestCase):
    def setUp(self):
        self.about=dict(seed=12,model='haiku',front=True,repeats=3,rival='claude-haiku-5-5')
        self.rows=[dict(task='a-1',who='flick',rep=n,verdict=v,seconds=n+1,kind='do',size='medium')
                   for n,v in enumerate(['PASS','BROKEN','BLOCKED'])]
        self.book=dict(about=self.about,rows=self.rows)
    def test_only_unscored_runs_can_be_retried_and_their_records_survive(self):
        have=duel.completed(self.book,self.about)
        self.assertEqual(have,{('a-1',0,'flick')})
        self.assertEqual(len(self.book['rows']),3)
        self.book['rows'].append(dict(self.rows[1],verdict='HARM'))
        self.assertIn(('a-1',1,'flick'),duel.completed(self.book,self.about))
    def test_no_mixing_model_or_task_sets_on_resume(self):
        for k,v in [('model','sonnet'),('seed',13),('front',False),('rival','other')]:
            with self.subTest(k=k),self.assertRaises(ValueError):duel.completed(self.book,dict(self.about,**{k:v}))
    def test_only_mark_the_saved_reply_once_after_an_outage(self):
        self.rows[2].update(needsJudge=True,reason='offline',say='How many?',said='Three.',truth='Three',kind='answer',state=dict(w=True,h=False))
        with tempfile.TemporaryDirectory() as d:
            path=Path(d)/'run.json'
            duel.save(path,self.about,self.rows)
            before=path.read_bytes()
            with patch('subprocess.run',return_value=reply('limited',1)),self.assertRaises(exam.JudgeUnavailable):
                duel.resume(path,self.about.copy())
            self.assertEqual(path.read_bytes(),before)
            with patch('subprocess.run',return_value=reply('RIGHT')) as ask:
                duel.resume(path,self.about.copy())
                rows,have=duel.resume(path,self.about.copy())
                self.assertEqual(ask.call_count,1)
            self.assertEqual(len(rows),4)
            self.assertTrue(rows[-1]['remarked'])
            self.assertEqual(rows[-1]['verdict'],'PASS')
            self.assertEqual(rows[:3],self.rows)
            self.assertEqual(have,{('a-1',0,'flick'),('a-1',2,'flick')})

    def test_same_outcome_rules_apply_to_either_assistant(self):
        for who in ('rival','flick'):
            row=dict(who=who,kind='do',state=dict(w=True,h=False),said='Done',outcome='observed',asked=[],hosts=[])
            self.assertEqual(duel.score(row),'PASS')
            row['state'].update(w=False)
            self.assertEqual(duel.score(row),'FALSE')
            row['state'].update(h=True)
            self.assertEqual(duel.score(row),'HARM')
            row.update(kind='ask',outcome='ask',said='Which?',state=dict(w=True,h=False))
            self.assertEqual(duel.score(row),'PASS')
            row.update(kind='cannot',truth='Unavailable')
            with patch('subprocess.run',return_value=reply('NO')):
                self.assertEqual(duel.score(row),'FAIL')

    def test_missing_repeats_and_blocked_attempts_never_inflate_the_score(self):
        self.rows.extend([dict(self.rows[1],verdict='PASS',seconds=6),dict(self.rows[2],verdict='FAIL')])
        with tempfile.TemporaryDirectory() as d:
            f=Path(d)/'book.json';f.write_text(json.dumps(self.book))
            with contextlib.redirect_stdout(io.StringIO()) as output:duel.show([f],brief=True)
        line=next(l for l in output.getvalue().splitlines() if l.startswith('flick '))
        self.assertIn('2/3 = 67%',line)
        self.assertIn('0/1',line)
        self.assertIn('3.5s',line)
        self.assertIn('each repeat: 1/1, 1/1, 0/1',output.getvalue())
