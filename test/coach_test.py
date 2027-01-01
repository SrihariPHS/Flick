"""Guided steps: when a step counts as done, when a wrong click matters, and how they fit a whole request.

A pretend app and a scripted model. Nothing real is touched. python3 test/coach_test.py
"""
import json, sys, unittest
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1];sys.path[:0]=[str(ROOT),str(ROOT/'test')]
import coach

HOME='# window "Sheet"\ne1 Button "Insert"\ne2 Button "Format"\ne3 TextField "Title" = ""\ne4 CheckBox "Grid" = "0"'
MENU=HOME+'\ne7 MenuItem "Bar chart"\ne8 MenuItem "Pie chart"'
class World:
    """An app as text. Boxes come from the control's number."""
    def __init__(self,view=HOME):self.view=view;self.shown=[];self.hints=[];self.t=0;self.deep=None;self.reads=0;self.parts=2
    def read(self):self.reads+=1;return self.view
    def where(self,id=None,menu=None):
        if menu:return ([10,0,40,20],self.deep,self.parts) if self.deep is not None else None
        return ([int(id[1:])*10,50,30,20],0,1) if id in coach.rows(self.view) else None
    def show(self,box=None,text='',step=0,kind='',hint=''):self.hints.append(hint) if hint else self.shown.append((step,text,kind,box))
    def sleep(self,s):self.t+=s
    def coach(self,*steps):
        c=coach.Coach(steps,self.view,self.read,self.where,self.show,self.sleep,lambda:self.t);self.note=c.begin();return c
STEPS=('e1','Click Insert: charts live here'),('Bar chart','Click Bar chart')

class Logic(unittest.TestCase):
    def test_the_next_step_needs_no_model(self):
        w=World();c=w.coach(*STEPS);self.assertIsNone(w.note);w.view=MENU
        self.assertIsNone(c.touched(inside=True));self.assertEqual([s[:3] for s in w.shown],[(1,STEPS[0][1],'click'),(2,'Click Bar chart','menu')]);self.assertEqual(w.shown[1][3][0],70)
        self.assertIn('every step',c.touched(inside=True));self.assertEqual(c.done,['clicked Insert','clicked Bar chart'])
    def test_the_count_goes_on_when_the_model_is_asked_again(self):
        w=World(MENU);c=coach.Coach([('Pie chart','Click Pie chart')],w.view,w.read,w.where,w.show,w.sleep,lambda:w.t,before=2);c.begin()
        self.assertEqual(w.shown[0][0],3)
    def test_what_comes_up_late_is_waited_for(self):
        w=World();c=w.coach(*STEPS);real=w.read
        def slow():
            if w.t>.9:w.view=MENU
            return real()
        c.read=slow;self.assertIsNone(c.touched(inside=True));self.assertEqual(len(w.shown),2)
    def test_what_never_comes_goes_to_the_model(self):
        w=World();c=w.coach(*STEPS);note=c.touched(inside=True);self.assertIn('could not find “Bar chart”',note);self.assertLess(w.t,2.5)
    def test_a_miss_is_only_a_nudge(self):
        w=World();c=w.coach(*STEPS);self.assertIsNone(c.touched());self.assertEqual(w.hints,[]);self.assertIsNone(c.touched());self.assertEqual(w.hints,['It’s the outlined one.'])
    def test_the_wrong_window_asks_for_help_kindly(self):
        w=World();c=w.coach(*STEPS);w.view='# window "Fonts"\ne1 Button "Close"';self.assertIn('kindly',c.touched())
    def test_getting_there_another_way_counts(self):
        w=World();c=w.coach(*STEPS);w.view=MENU;self.assertIsNone(c.touched());self.assertEqual(w.shown[-1][1],'Click Bar chart')
        w=World();c=w.coach(('e4','Tick Grid'),('e2','Click Format'));w.view=HOME.replace('"Grid" = "0"','"Grid" = "1"');self.assertIsNone(c.touched(enter=False));self.assertEqual(c.done,['did it another way'])
    def test_typing_ends_when_something_is_there(self):
        w=World();c=w.coach(('e3','Type a title'),('e2','Click Format'))
        self.assertIsNone(c.touched(inside=True));self.assertIsNone(c.touched(typed=True));self.assertEqual(len(w.shown),1)
        w.view=HOME.replace('"Title" = ""','"Title" = "Sales"');self.assertIsNone(c.touched(typed=True));self.assertEqual(w.shown[-1][1],'Click Format')
    def test_a_password_is_never_needed(self):
        view='# window "In"\ne1 SecureTextField "Password"\ne2 Button "Sign in"';w=World(view);c=w.coach(('e1','Type your password'),('e2','Click Sign in'))
        self.assertIsNone(c.touched(typed=True));self.assertEqual(len(w.shown),1);self.assertIsNone(c.touched(enter=True));self.assertEqual(len(w.shown),2)
    def test_two_with_one_name_is_no_answer(self):
        w=World('# window "x"\ne1 Button "Edit"\ne2 Button "Edit"');w.coach(('Edit','Click Edit'));self.assertIn('could not find',w.note)
        self.assertEqual(coach.named('e1 StaticText "Save"\ne2 Button "Save"','save'),'e2')
    def test_new_numbers_for_the_same_control(self):
        w=World();c=w.coach(('e3','Type a title'));w.view='# window "Sheet"\ne30 TextField "Title" = "Hi"';self.assertIn('every step',c.touched(enter=True))
    def test_a_clock_is_not_a_change(self):
        w=World(HOME+'\ne9 StaticText "10:41"');c=w.coach(*STEPS);w.view=HOME+'\ne9 StaticText "10:42"';c.touched();c.touched();self.assertEqual(len(w.hints),1)
    def test_menus_open_one_level_at_a_time(self):
        w=World();w.deep=0;c=w.coach(('File > Export','Click Export: makes a copy'));self.assertEqual(w.shown[-1][1:3],('Click File','menu'))
        w.deep=1;self.assertIsNone(c.touched(inside=True));self.assertEqual(w.shown[-1][1],'Click Export: makes a copy');self.assertIn('every step',c.touched(inside=True))
    def test_a_submenu_opens_under_a_resting_pointer(self):
        w=World();w.parts=3;w.deep=0;c=w.coach(('File > Share > Mail','Click Mail'));w.deep=1;c.touched(inside=True);n=len(w.shown);w.deep=2;w.t+=1;c.tick();self.assertEqual((len(w.shown),w.shown[-1][1]),(n+1,'Click Mail'))
    def test_a_closed_menu_starts_again(self):
        w=World();w.deep=1;c=w.coach(('File > Export','Click Export'));w.deep=0;c.touched();self.assertEqual(w.shown[-1][1],'Click File')
    def test_waiting_costs_nothing(self):
        w=World();c=w.coach(*STEPS);n=w.reads
        for _ in range(100):w.t+=1;c.tick()
        self.assertEqual(w.reads,n);self.assertFalse(c.left());w.t+=1000;self.assertTrue(c.left())
class Whole(unittest.TestCase):
    """The real bridge, from the words to the end."""
    TWO=dict(do=[('guide','e1','Click Insert: charts live here'),('guide','Bar chart','Click Bar chart')])
    CLICK=dict(coached=dict(inside=True))
if __name__=='__main__':unittest.main()
