import json,os,sys,unittest
from unittest.mock import patch
sys.path.insert(0,os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import video

def page(rows=(),about=''):
    data={'x':[{'macroMarkersListItemRenderer':{'title':{'simpleText':n},'timeDescription':{'simpleText':t}}} for t,n in rows]}
    return '<script>var ytInitialPlayerResponse = '+json.dumps({'videoDetails':{'shortDescription':about}})+';</script><script>var ytInitialData = '+json.dumps(data)+';</script>'
CHROME='# window "Knots - YouTube - Google Chrome"\ne1 TextField "Address and search bar" = "youtube.com/watch?v=abcdefghijk&t=3"\n'
SAFARI='# window "(2) Fix a tap - YouTube"\ne1 TextField "smart search field" = "youtube.com"\ne2 Slider "Seek slider" = "3"\n'

class Video(unittest.TestCase):
    def setUp(self):video.known.clear()
    def test_named_parts_come_with_their_seconds(self):
        with patch('video.fetch',return_value=page([('0:00','Rope'),('1:02:05','Pull it tight'),('0:00','Rope')])):
            said=video.hint('skip to where they pull it tight',CHROME)
        self.assertIn('3725 s (1:02:05) Pull it tight',said);self.assertEqual(said.count('Rope'),1)
    def test_times_written_under_the_video_count_as_parts(self):
        with patch('video.fetch',return_value=page(about='Tools 10:30 am\n0:00 Intro\n▶ 2:15 - The glue\nBuy at x.com')):
            self.assertEqual(video.parts('abcdefghijk'),[('0:00','Intro'),('2:15','The glue')])
    def test_no_parts_means_no_made_up_time(self):
        with patch('video.fetch',return_value=page()):self.assertIn('never make up a time',video.hint('find the bit about glue',CHROME))
    def test_no_internet_is_not_an_error(self):
        with patch('video.fetch',side_effect=OSError):self.assertIn('no list of parts',video.hint('jump to the end part',CHROME))
    def test_only_for_a_moment_in_an_open_video(self):
        with patch('video.fetch',side_effect=AssertionError):
            self.assertEqual(video.hint('pause it',CHROME),'')
            self.assertEqual(video.hint('find the part about glue','# window "Tap parts - Google Search"'),'')
            self.assertEqual(video.hint('find the part about glue','# window "cats - YouTube"\ne3 Link "a"'),'')
    def test_safari_shows_no_address_so_the_exact_title_finds_it(self):
        found=lambda *t:'ytInitialData = '+json.dumps({'a':[{'videoRenderer':{'videoId':v,'title':{'runs':[{'text':n}]}}} for v,n in t]})
        with patch('video.fetch',side_effect=[found(('aaaaaaaaaaa','Fix a tap fast'),('bbbbbbbbbbb','Fix a tap')),page([('0:20','Washer')])]) as f:
            self.assertIn('20 s (0:20) Washer',video.hint('skip to the washer part',SAFARI));self.assertIn('v=bbbbbbbbbbb',f.call_args[0][0])
        video.known.clear()
        with patch('video.fetch',return_value=found(('aaaaaaaaaaa','Fix a tap'),('bbbbbbbbbbb','Fix a tap'))) as f:
            self.assertIn('no list of parts',video.hint('skip to the washer part',SAFARI));self.assertEqual(f.call_count,1)
if __name__=='__main__':unittest.main()
