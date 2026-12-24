"""Exact answers to self-contained arithmetic. Anything else stays with the assistant."""
from fractions import Fraction
import re

NUMBER = r'[0-9]{1,12}(?:\.[0-9]{1,8})?'
PREFIX = re.compile(r"^(?:please )?(?:(?:what(?:['’]?s| is)|how much is|calculate|work out|what does) )?")
OPERATORS = {'times':'*', 'multiplied by':'*', 'x':'*', '×':'*', 'plus':'+',
             'minus':'-', '−':'-', 'divided by':'/', '÷':'/'}

def answer(words):
    if len(words)>160:return None
    text=PREFIX.sub('', ' '.join(words.lower().split())).rstrip('?.').strip()
    text=re.sub(r' (?:please|equal)$','',text).rstrip(' =')
    if re.fullmatch(r'(?:[0-9]{4}[-/][0-9]{1,2}[-/][0-9]{1,2}|[0-9]{1,2}[-/][0-9]{1,2}[-/][0-9]{2,4})',text):return None
    percent=re.fullmatch(f'({NUMBER}) *(?:%|percent|per cent) (of|off) ({NUMBER})',text)
    if percent:
        rate=Fraction(percent[1])/100
        result=Fraction(percent[3])*(rate if percent[2]=='of' else 1-rate)
    else:
        text=re.sub(r'^(?:a )?half of ', '0.5*', text)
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
