import os,sys,unittest
sys.path.insert(0,os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import hello,live
YES=['yo', 'yoo', 'yooo', 'Hi', 'hey flick', 'hello there', "what's up", 'whats up bro', 'sup', 'wassup', "yo what's up", 'good morning', "G'day mate", 'thanks', 'thank you so much', 'ok thanks', 'cheers mate', 'bye', 'good night', 'you there?', 'are you there', 'testing 1 2 3', 'is this working?', 'how are you', "how's it going"]
NO=['yo open chrome', 'hey can you play music', 'hi mum', "what's up with my wifi", 'test the printer', 'thanks giving recipes', 'how are you going to do it', 'later today remind me', 'this', 'no', 'yes', 'ok', 'good', 'up', 'working', 'say hi to mum', 'hello kitty', 'remind me later', 'is it raining']
class Hello(unittest.TestCase):
    def test_a_greeting_is_answered_at_once(self):
        for said in YES:self.assertTrue(hello.answer(said),said)
    def test_anything_to_do_is_left_alone(self):
        for said in NO:self.assertIsNone(hello.answer(said),said)
    def test_noise_and_praise_are_answered_only_when_typed(self):
        for said in ('huu','hmm','um','lol nice','nice one!','you are awesome','love it','haha','cool, great job'):self.assertTrue(hello.answer(said,True),said);self.assertIsNone(hello.answer(said),said)
        for said in ('ok','no','nice restaurant near me','cool the room','great wall of china','love song','good notes','perfect squares'):self.assertIsNone(hello.answer(said,True),said)
    def test_chatter_wants_words_and_a_job_does_not(self):
        for said in ('lol','nice one','huu','you are awesome','love it','haha'):self.assertTrue(live.wants_answer(said),said)
        for said in ('calculator','louder','dark mode','do it','yes','next','spotify','nice restaurant near me','open it','make it cool','Good Notes'):self.assertFalse(live.wants_answer(said),said)
if __name__=='__main__':unittest.main()
