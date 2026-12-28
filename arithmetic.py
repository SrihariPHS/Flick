"""Exact answers to self-contained arithmetic. Anything else stays with the assistant."""
from fractions import Fraction
from decimal import Decimal
import re

NUMBER = r'[0-9]{1,12}(?:\.[0-9]{1,8})?'
PREFIX = re.compile(r"^(?:please )?(?:(?:what(?:['’]?s| is)|how much is|calculate|work out|what does) )?")
OPERATORS = {'times':'*', 'multiplied by':'*', 'x':'*', '×':'*', 'plus':'+',
             'minus':'-', '−':'-', 'divided by':'/', '÷':'/'}

WORDS={w:str(n) for n,w in enumerate('two three four five six seven eight nine ten eleven twelve'.split(),2)}
SUM=re.compile(r'\{=\s*([^{}]{1,400})\}')
def fill(text,plain=False):
    """Work out every {=12.50+8} in something the assistant wrote. It writes the sum and Flick does it, since models
    get sums wrong. Money stays money: 12.5+8 is 20.50 when a part of it was written with cents. None if one can't be read."""
    broken=[]
    def work(m):
        sum_=re.sub(r'(?<=\d),(?=\d{3}\b)|[$£€₹\s]','',m[1])
        try:value=evaluate(sum_)
        except (ValueError,ZeroDivisionError):broken.append(m[0]);return m[0]
        cents=bool(re.search(r'\.\d\d(?!\d)',sum_)) and not re.search(r'\.\d{3}',sum_)
        shown=f'{float(value):,.2f}' if cents else f'{int(value):,}' if value.denominator==1 else f'{float(value):,.4f}'.rstrip('0').rstrip('.')
        shown=shown.replace(',','') if plain else shown
        return shown if abs(value)<10**15 else m[0]
    done=SUM.sub(work,text)
    done=re.sub(r'(?<![\w.,])([$£€]?\d[\d,.]*\d|\d) = \1(?!\w|[.,]\d)',r'\1',done) # both sides of it were worked out
    return None if broken else done
def loose(text):
    """“$60/3 each” is a sum nobody worked out. Only an amount of money: 24/7 and 1/2 are what they look like."""
    return re.sub(r'(?<![\w{=/.,])([$£€])(\d[\d,]*(?:\.\d+)?(?:\s*[-+*/×÷]\s*[$£€]?\d[\d,]*(?:\.\d+)?)+)(?![\w/])(?!\s*(?:=|a |per ))',lambda m:m[1]+'{='+m[2]+'}' if re.search(r'[*/×÷]',m[2]) else m[0],text)
def evaluate(text):
    """+ - * / and brackets, exactly. Reads tokens one by one and never runs anything."""
    tokens=re.findall(r'\d+(?:\.\d+)?|[-+*/()%]',text.replace('×','*').replace('÷','/').replace('−','-'))
    if ''.join(tokens)!=text.replace('×','*').replace('÷','/').replace('−','-') or not 1<=len(tokens)<=200:raise ValueError(text)
    at=0
    def peek():return tokens[at] if at<len(tokens) else ''
    def take():
        nonlocal at
        at+=1;return tokens[at-1] if at<=len(tokens) else ''
    def part(depth):
        t=take()
        if t=='-':return -part(depth)
        if t=='(':
            if depth>20:raise ValueError(text)
            v=whole(depth+1)
            if take()!=')':raise ValueError(text)
        elif re.match(r'\d',t):v=Fraction(t)
        else:raise ValueError(text)
        while peek()=='%':take();v/=100
        return v
    def product(depth):
        v=part(depth)
        while peek() in ('*','/') and peek():
            v=v*part(depth) if take()=='*' else v/part(depth)
        return v
    def whole(depth):
        v=product(depth)
        while peek() in ('+','-') and peek():
            v=v+product(depth) if take()=='+' else v-product(depth)
        return v
    v=whole(0)
    if at!=len(tokens):raise ValueError(text)
    return v

def answer(words):
    if len(words)>160:return None
    text=PREFIX.sub('', ' '.join(words.lower().split())).rstrip('?.').strip()
    text=re.sub(r' (?:please|equal)$','',text).rstrip(' =')
    if re.fullmatch(r'(?:[0-9]{4}[-/][0-9]{1,2}[-/][0-9]{1,2}|[0-9]{1,2}[-/][0-9]{1,2}[-/][0-9]{2,4})',text):return None
    # "4-4-2", "9-5" or "24/7" said alone is a formation, a shift or an idiom. A sum someone types has signs that mean only that, or spaces.
    if re.fullmatch(r'[0-9.]+(?:[-/][0-9.]+)+',text) and not re.search(r'(?i)what|how much|calculate|work out|=',words):return None
    # "Split 135 equally between five people" is a division.
    share=re.fullmatch(f'(?:split|share|divide)(?: up)? [$£€]?({NUMBER})(?: dollars| bucks| pounds| euros)?(?: equally| evenly| up)? (?:between|among|amongst|by|for|into)(?: the)? ({NUMBER}|[a-z]+)(?: of us| people| ways| friends| kids| parts)?(?: equally| evenly)?',text)
    if share and (n:=WORDS.get(share[2],share[2])) and re.fullmatch(NUMBER,n) and Fraction(n):text=share[1]+'/'+n
    percent=re.fullmatch(f'({NUMBER}) *(?:%|percent|per cent) (of|off) ({NUMBER})',text)
    if percent:
        rate=Fraction(percent[1])/100
        result=Fraction(percent[3])*(rate if percent[2]=='of' else 1-rate)
    else:
        text=re.sub(r'^(?:a )?half of ', '0.5*', text)
        # "15% of 240 plus 12": the percentage is one number of the sum.
        def part(m):
            share=Fraction(m[1])/100;value=Fraction(m[3])*(share if m[2]=='of' else 1-share)
            return format(Decimal(value.numerator)/Decimal(value.denominator),'f')
        text=re.sub(f'({NUMBER}) *(?:%|percent|per cent) (of|off) ({NUMBER})(?![0-9.])',part,text)
        for word,op in OPERATORS.items():
            text=text.replace(word,op)
        # Parse a flat expression, accumulating products before sums. No code execution.
        tokens=re.split(r' *([+*/-]) *',text)
        if not 3<=len(tokens)<=31 or not all(re.fullmatch(NUMBER,n) for n in tokens[::2]):return None
        total,term=0,Fraction(tokens[0])
        for op,n in zip(tokens[1::2],tokens[2::2]):
            value=Fraction(n)
            if op=='*':term*=value
            elif op=='/':
                if not value:return None
                term/=value
            else:total,term=total+term,value if op=='+' else -value
        result=total+term
    # Don't silently round non-terminating or excessively precise results.
    scaled=result*10**10
    if scaled.denominator!=1 or abs(result)>=10**18:return None
    whole,part=divmod(abs(scaled.numerator),10**10)
    return ('-' if result<0 else '')+f'{whole}.{part:010d}'.rstrip('0').rstrip('.')
