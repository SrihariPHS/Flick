import json,os,stat,sys,tempfile,time,unittest
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import kit,mend,live
kit.load();import web

SAID='#!'+sys.executable+'''
import json,sys,time,os
sys.stdin.readline();out=lambda **d:print(json.dumps(d),flush=True)
if os.environ.get('SLOW'):time.sleep(30)
out(type='assistant',message=dict(content=[dict(type='tool_use',name='WebSearch',input=dict(query='x'))]))
out(type='assistant',message=dict(content=[dict(type='tool_use',name='WebFetch',input=dict(url='https://www.aloft.example/book'))]))
out(type='user',message=dict(content=[dict(type='tool_result',content='Adults $1,299.00 or $319. Also see beyond.example')]))
out(type='result',structured_output=json.loads(os.environ['REPLY']))
'''
def option(**d):return dict(dict(name='Aloft, sunrise',price='$319 each',note='An hour',url='https://www.aloft.example/book'),**d)

class Web(unittest.TestCase):
    def setUp(self):
        self.dir=tempfile.TemporaryDirectory();cli=Path(self.dir.name)/'claude';cli.write_text(SAID);cli.chmod(0o700)
        self.path=os.environ['PATH'];os.environ['PATH']=self.dir.name+os.pathsep+self.path;web.CLAUDE='sonnet'
    def tearDown(self):
        os.environ['PATH']=self.path;os.environ.pop('SLOW',None);web.CLAUDE='';self.dir.cleanup()
    def find(self,options,needs=('day','people'),**job):
        os.environ['REPLY']=json.dumps(dict(title='Rides',options=options,question='"Which one?"',needs=list(needs)))
        self.told=[];return kit.call('web.find','balloon rides',kit.Job(self.told.append,words='book me a balloon ride',**job))
    def test_what_was_found_becomes_cards_and_the_next_move_is_theirs(self):
        r=self.find([option(),option(name='Beyond',url='https://beyond.example/x',price='$1,299')])
        self.assertTrue(r.ok and r.over);self.assertEqual(r.done,'Which one?');self.assertEqual([o['price'] for o in r.options['items']],['$319 each','$1,299'])
        self.assertEqual(r.options['needs'],['day','people']);self.assertIn('Reading aloft.example',self.told)
    def test_a_price_or_a_place_no_page_had_is_not_shown(self):
        r=self.find([option(price='$199 each'),option(name='Made up',url='https://nowhere.example/book'),option(name='Script',url='javascript:alert(1)'),option(name='Part',price='$31 each')])
        self.assertEqual([(o['name'],o['price']) for o in r.options['items']],[('Aloft, sunrise',''),('Part','')])
    def test_nothing_found_is_said_and_stopping_works(self):
        self.assertFalse(self.find([]).ok)
        os.environ['SLOW']='1';began=time.time();self.assertFalse(self.find([option()],stopped=lambda:time.time()-began>.5).ok);self.assertLess(time.time()-began,5)
    def test_the_cards_reach_the_person_as_a_question(self):
        lane=live.Live(dict(text='book me a balloon ride'),'Folio pid=1 front\n# window "Index"','Folio','low');lane.begin()
        lane.answered([('web.find','x')],[self.find([option()])]);lane.end=lane.end or ("look","");kind,end=lane.judge();self.assertEqual((kind,end['outcome'],end['done'],len(end['options']['items'])),('finish','ask','Which one?',1))
    def test_a_hot_air_balloon_is_not_a_hot_laptop(self):
        for words in ('book me a hot air balloon ride in the hunter valley','find me a hot tub','book a full day tour','buy hot chocolate','put 2 litres of full cream milk in my trolley','play the full album'):self.assertEqual(mend.areas(words),[],words)
        for words in ('why is my laptop so hot','my mac is running hot','fix my hot laptop'):self.assertIn('heat',mend.areas(words),words)
    def test_a_web_address_opens_in_one_step_and_nothing_else_does(self):
        self.assertEqual(live.command(dict(verb='web',on='',text='www.google.com/maps/dir/?api=1&destination=Opera House')),('app',(live.BROWSER,'https://www.google.com/maps/dir/?api=1&destination=Opera%20House')))
        for bad in ('javascript:alert(1)','file:///etc/hosts','x-apple:run','/etc/hosts',''):self.assertIsNone(live.command(dict(verb='web',on='',text=bad)),bad)
    def test_cards_from_the_page_keep_only_prices_that_are_on_it(self):
        r=kit.call('web.show',dict(title='Flights',items=[dict(name='Air India direct',price='$1,240'),dict(name='Cheap',price='$99')],needs=['day','x']),kit.Job())
        self.assertEqual(r.options['needs'],['day']);lane=live.Live('App','# window "Flights"\ne1 StaticText "Air India from $1,240"');lane.answered([('web.show','x')],[r])
        self.assertEqual([i['price'] for i in lane.options['items']],['$1,240',''])
    def test_a_sold_out_day_is_theirs_to_decide(self):
        self.assertTrue(live.TAKEN.search('Saturday is sold out. Friday or Sunday?'));self.assertFalse(live.TAKEN.search('Shall I carry on?'))

    def test_only_fetched_or_search_result_urls_are_cards(self):
        found=dict(options=[option(url='https://evil.example/buy')])
        self.assertEqual(web.checked(found,'PAGE https://good.example/page\nThe page mentions https://evil.example/buy'),[])
        self.assertEqual(web.checked(found,'The page text mentions https://evil.example/buy'),[])
        self.assertEqual(web.checked(found,'RESULT https://evil.example/buy\nSearch result snippet'),[dict(name='Aloft, sunrise',price='',note='An hour',url='https://evil.example/buy')])

    def test_card_price_is_from_that_card_page(self):
        found=dict(options=[option(price='$319 each'),option(name='Other',url='https://other.example/buy',price='$319')])
        pages='PAGE https://www.aloft.example/book\nAdults $319.\nPAGE https://other.example/buy\nAdults $99.'
        cards=web.checked(found,pages)
        self.assertEqual([x['price'] for x in cards],['$319 each',''])

if __name__=='__main__':unittest.main()
