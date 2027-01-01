"""The weather, straight from a forecast and without a model or a browser. Only the name of a place is sent."""
import json, os, re, time, urllib.parse, urllib.request
import kit
from kit import tool, Refused

SKY={0:'clear',1:'mostly clear',2:'partly cloudy',3:'cloudy',45:'fog',48:'icy fog',51:'light drizzle',53:'drizzle',55:'heavy drizzle',56:'freezing drizzle',57:'freezing drizzle',61:'light rain',63:'rain',65:'heavy rain',66:'freezing rain',67:'freezing rain',
     71:'light snow',73:'snow',75:'heavy snow',77:'snow grains',80:'light showers',81:'showers',82:'heavy showers',85:'snow showers',86:'heavy snow showers',95:'thunderstorms',96:'thunderstorms with hail',99:'thunderstorms with hail'}
SHORT={'uk':'united kingdom','gb':'united kingdom','usa':'united states','us':'united states','uae':'united arab emirates','nz':'new zealand','nsw':'new south wales','vic':'victoria','qld':'queensland','wa':'western australia','sa':'south australia','tas':'tasmania','act':'australian capital territory','nt':'northern territory','ca':'california','ny':'new york','tx':'texas','fl':'florida'}
def fetch(address,**q):
    try:
        with urllib.request.urlopen(address+'?'+urllib.parse.urlencode(q),timeout=6) as r:return json.load(r)
    except (OSError,ValueError):raise Refused('The forecast could not be reached. Look it up in the browser instead.')
def here():
    """The city this computer's clock is set to, which is near enough when they named no place."""
    try:zone=os.path.realpath('/etc/localtime').partition('zoneinfo/')[2]
    except OSError:zone=''
    return zone.rpartition('/')[2].replace('_',' ')
def spot(place):
    name,_,region=(p.strip() for p in place.partition(','))
    rows=fetch('https://geocoding-api.open-meteo.com/v1/search',name=name,count=10,language='en',format='json').get('results') or []
    zone=os.path.realpath('/etc/localtime').partition('zoneinfo/')[2] if os.path.exists('/etc/localtime') else ''
    says=lambda r:' '.join(str(r.get(k) or '') for k in ('admin1','country','country_code')).casefold()
    if region:rows=[r for r in rows if all(any(x in says(r) for x in (w.strip(),SHORT.get(w.strip(),w.strip()))) for w in region.casefold().split(','))]
    # Of several with one name, the one in their own country comes before a bigger one far away.
    home=next((r.get('country_code') for r in rows if r.get('timezone')==zone),'')
    rows.sort(key=lambda r:-(r.get('country_code')==home)) if home and not region else None
    return rows[0] if rows else None

@tool('web.weather','the weather for the next 7 days at once, without opening anything: now, each day, and rain by the hour for today and tomorrow. place: a town or city, with the state or country if they said it, or "" for where they are',says='Checking the forecast')
def weather(job,place=''):
    place=' '.join(str(place or '').split())[:80];asked=place or here()
    found=spot(asked) if asked else None
    if not found:raise Refused(f'No place called “{place}” was found. Ask which town they mean.' if place else 'Ask which town they mean.')
    us=found.get('country_code')=='US'
    d=fetch('https://api.open-meteo.com/v1/forecast',latitude=found['latitude'],longitude=found['longitude'],timezone='auto',forecast_days=7,current='temperature_2m,apparent_temperature,weather_code,wind_speed_10m',
            daily='weather_code,temperature_2m_max,temperature_2m_min,precipitation_probability_max,precipitation_sum,wind_speed_10m_max,uv_index_max,sunrise,sunset',hourly='precipitation_probability,temperature_2m',**(dict(temperature_unit='fahrenheit',wind_speed_unit='mph') if us else {}))
    try:
        t='°F' if us else '°C';w='mph' if us else 'km/h';n=d['current'];y=d['daily'];h=d['hourly']
        out=[f"{found['name']}, {found.get('admin1') or found.get('country') or ''}".strip(', ')+('' if place else ' (from this computer’s time zone. Say the place in the answer)'),
             f"Now: {round(n['temperature_2m'])}{t}, feels like {round(n['apparent_temperature'])}, {SKY.get(n['weather_code'],'')}, wind {round(n['wind_speed_10m'])} {w}"]
        for i,day in enumerate(y['time']):
            name=('Today, ' if i==0 else 'Tomorrow, ' if i==1 else '')+time.strftime('%A %d %B',time.strptime(day,'%Y-%m-%d'))
            out.append(f"{name}: {SKY.get(y['weather_code'][i],'')}, {round(y['temperature_2m_min'][i])} to {round(y['temperature_2m_max'][i])}{t}, rain {y['precipitation_probability_max'][i] or 0}% ({y['precipitation_sum'][i] or 0} mm), wind to {round(y['wind_speed_10m_max'][i])} {w}, UV {round(y['uv_index_max'][i] or 0)}, sun {y['sunrise'][i][11:]} to {y['sunset'][i][11:]}")
        for i,name in ((0,'today'),(1,'tomorrow')):
            out.append(f'Rain chance by the hour {name}: '+', '.join(f"{k%24}h {h['precipitation_probability'][k] or 0}%" for k in range(i*24+6,i*24+24,3)))
    except (KeyError,IndexError,TypeError,ValueError):raise Refused('The forecast could not be read. Look it up in the browser instead.')
    return '\n'.join(out)+'\nAnswer in one or two short sentences with only what they asked, and an umbrella or sunscreen if it matters.'
