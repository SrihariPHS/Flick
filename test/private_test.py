"""What leaves for a model once someone has saved their details: never the details, whatever shape they are in."""
import base64, io, json, os, shutil, subprocess, sys, tempfile, unittest
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1];sys.path[:0]=[str(ROOT),str(ROOT/'test')]
os.environ['FLICK_PLAIN']='1'
import kit, person
kit.load()
MINE={'full name':'Rosa Lind','phone':'0412 345 678','email':'Rosa.Lind@example.com','address':'12 Elm Street, Parramatta NSW 2150','date of birth':'14/3/1950','medicare':'2123 45670 1','passport':'PA1234567'}
# The same details as pages and people write them.
SEEN=dict(phone=['0412345678','0412-345-678','+61 412 345 678','(0412) 345 678','+61412345678','61 (0)412 345 678'],email=['rosa.lind@example.com','ROSA.LIND@EXAMPLE.COM'],
    address=['12 Elm Street, Parramatta NSW 2150','12 elm st parramatta nsw 2150','12 Elm St.','12 Elm Street\nParramatta NSW 2150','12  Elm Street'],
    medicare=['2123456701','2123 45670 1','2123-45670-1'],passport=['PA1234567','pa1234567'])
SEEN['date of birth']=['14/03/1950','14/3/50','1950-03-14','3/14/1950','14 March 1950','14th of March, 1950','Mar 14, 1950','March 14 1950','14-Mar-1950','14.3.1950']
class Home(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory();self.old=os.environ.get('FLICK_DATA');os.environ['FLICK_DATA']=self.tmp.name;self.have(MINE)
    def tearDown(self):
        self.tmp.cleanup()
        if self.old is None:os.environ.pop('FLICK_DATA',None)
        else:os.environ['FLICK_DATA']=self.old
    def have(self,found):person.keep(found)
class Words(Home):
    def test_every_way_a_page_writes_them(self):
        for name,ways in SEEN.items():
            for way in ways:
                with self.subTest(way):self.assertEqual(person.mask(f'x: {way}, y'),'x: {me.'+name+'}, y')
    def test_short_details_are_hidden_in_fields_only(self):
        self.have({'full name':'Rosa Lind','postcode':'2150'})
        for value in ('Rosa Lind','Rosa','Lind','2150'):
            page=f'e1 TextField "Entry" = "{value}"'
            self.assertNotIn(value,person.mask(page));self.assertEqual(person.mask('Search for '+value),'Search for '+value)
    def test_other_things_stay(self):
        for text in ('Rosa Lind','Parramatta','0412 345 679','9041234567812','12 Elmwood Street','14/3/1951','Room 14, March 1950s hits','e14 Button "Mar 14"','PA12345678','$2,150'):
            with self.subTest(text):self.assertEqual(person.mask(text),text)
    def test_numbers_from_other_countries(self):
        self.have({'phone':'+1 415 555 0123'})
        for way in ('(415) 555-0123','+1 415-555-0123','14155550123','415.555.0123'):self.assertEqual(person.mask(way),'{me.phone}',way)
        self.have({'phone':'+44 7700 900123'});self.assertEqual(person.mask('07700 900123'),'{me.phone}')
    def test_parts_of_what_is_saved(self):
        self.assertEqual(person.real('{me.first name}|{me.last name}|{me.street}|{me.suburb}|{me.state}|{me.postcode}|{me.day of birth}|{me.year of birth}'),'Rosa|Lind|12 Elm Street|Parramatta|NSW|2150|14|1950')
        self.have({'address':'the blue house','full name':'Cher','date of birth':'spring'});self.assertEqual(person.parts(person.details()),{})
        self.have({'suburb':'Manly','address':MINE['address']});self.assertEqual(person.real('{me.suburb}'),'Manly')
    def test_a_secret_said_along_with_it_is_not_saved(self):
        for value in ('4 Elm Rd, and my pin 1234','4 Elm Rd my pin is 1234','12 High St, password hunter2','4 Elm Rd, cvv 123'):
            with self.assertRaises(person.Refused,msg=value):person.save('address',value)
        for value in ('12 Pin Oak Drive, Dunmore','3 Secret Garden Lane 2','Pin Oak Court 14'):self.assertEqual(person.save('address',value),'address',value)
    def test_nothing_saved_costs_nothing(self):
        self.have({});big='x'*500000;self.assertIs(person.outgoing(big),big)
    def test_reading_a_long_page_stays_quick(self):
        import time
        page='\n'.join(f'e{n} StaticText = "Row {n}, 14 March, 0{n*7919%10**9}, 12 Station Street"' for n in range(4000));began=time.process_time();person.mask(page);self.assertLess(time.process_time()-began,.5)
class Out(Home):
    def test_the_gate_reaches_into_any_message(self):
        pipe=io.StringIO();gate=person.Gate(pipe)
        for name,ways in SEEN.items():
            for way in ways:gate.write(json.dumps(dict(method='turn/start',params=dict(input=[dict(type='text',text='call '+way)],deep=[[way]]))) +'\n');gate.write('plain words '+way)
        sent=pipe.getvalue()
        for ways in SEEN.values():
            for way in ways:self.assertNotIn(way.casefold(),sent.casefold());self.assertNotIn(json.dumps(way)[1:-1].casefold(),sent.casefold())
        for line in sent.splitlines():
            if line.startswith('{"'):json.loads(line.partition('}plain')[0] if '}plain' in line else line)
class Told(Home):
    def test_said_to_flick_and_heard_by_no_model(self):
        for words,name,value in (("save my phone number, it's 0412 345 678",'phone','0412 345 678'),('remember my email is rosa@example.com please','email','rosa@example.com'),('hey flick can you save my address as 12 Elm Street, Parramatta','address','12 Elm Street, Parramatta'),('update my date of birth to 14 March 1950','date of birth','14 March 1950')):
            self.assertEqual(person.told(words),(name,value),words)
        for words in ('save my phone number','remember my password is Tulip4412','save my work as report 2','what is my address','change my address on the form in front to 12 Elm Street and send it','remember my email to Sam is about 2 things','change my email on this account to new@example.org','update my address on this order to 123 Main Street'):
            self.assertIsNone(person.told(words),words)
    def test_scheduled_request_is_masked_before_it_is_saved(self):
        import later
        got=[];person.keep({'phone':'0412 345 678'})
        job=kit.Job(words='every morning remind me to call 0412 345 678',app=lambda q:(got.append(q),dict(ok=True))[1])
        at=(__import__('datetime').datetime.now()+__import__('datetime').timedelta(hours=1)).strftime('%Y-%m-%d %H:%M')
        self.assertTrue(kit.call('later.add',dict(say='call',at=at,do='call 0412 345 678',every='every morning'),job).ok)
        self.assertNotIn('0412',str(got));self.assertIn('{me.phone}',str(got))
del Home
if __name__=='__main__':unittest.main()
