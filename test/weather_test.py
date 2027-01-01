import sys,unittest
from pathlib import Path
sys.path.insert(0,str(Path(__file__).resolve().parents[1]))
import kit,weather
PLACES=[dict(name='Newcastle',admin1='England',country='United Kingdom',country_code='GB',timezone='Europe/London',latitude=1,longitude=1),dict(name='Newcastle',admin1='New South Wales',country='Australia',country_code='AU',timezone='Australia/Sydney',latitude=2,longitude=2)]
def fetch(address,**q):
    if 'geocoding' in address:return dict(results=PLACES if q['name']=='Newcastle' else [])
    fetch.asked=q;day=dict(weather_code=[61]*7,temperature_2m_max=[28.4]*7,temperature_2m_min=[19.6]*7,precipitation_probability_max=[80]*7,precipitation_sum=[4.2]*7,wind_speed_10m_max=[20]*7,uv_index_max=[9]*7,sunrise=['2026-12-28T05:45']*7,sunset=['2026-12-28T20:08']*7)
    return dict(current=dict(temperature_2m=22,apparent_temperature=24,weather_code=0,wind_speed_10m=5),daily=dict(day,time=[f'2026-12-{28+i}' if i<4 else f'2027-01-0{i-3}' for i in range(7)]),hourly=dict(precipitation_probability=[10]*168,temperature_2m=[20]*168))
class Weather(unittest.TestCase):
    def setUp(self):self.old=weather.fetch;weather.fetch=fetch
    def tearDown(self):weather.fetch=self.old
    def test_the_place_they_mean_and_a_week_of_days(self):
        for place,where in (('Newcastle, UK','England'),('Newcastle, NSW','New South Wales'),('Newcastle, england','England')):self.assertIn(where,weather.weather(None,place).splitlines()[0],place)
        said=weather.weather(None,'Newcastle, NSW');self.assertIn('Tomorrow, Tuesday 29 December: light rain, 20 to 28°C, rain 80%',said);self.assertEqual(said.count('sun 05:45'),7)
    def test_an_unknown_place_is_asked_about(self):
        for place in ('Nowhereville','Newcastle, Peru'):
            with self.assertRaises(kit.Refused):weather.weather(None,place)
if __name__=='__main__':unittest.main()
