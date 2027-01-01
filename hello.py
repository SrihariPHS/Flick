"""Greetings and thanks, answered at once. No model is needed to say hello, and none may take one for a job.
Quick.hello in Quick.swift is the same."""
import re

TO=r"(?:[\s,]+(?:there|again|flick|mate|bro|man|dude|buddy|everyone|a lot|so much|heaps|very much|for that))*"
SAYS=[(re.compile(r"(?i)(?:"+words+")"+TO),reply) for words,reply in (
    (r"(?:y+o+|h+i+|h+e+y+(?:a|o)*|hiya|h+e+l+o+|howdy|g['’]?day|good (?:morning|afternoon|evening)|w?h?[ao]?ss?up|what['’]?s up)(?:[\s,]+(?:y+o+|h+i+|h+e+y+|what['’]?s up))*",'Hey! What do you need?'),
    (r"(?:are )?(?:you|u) (?:there|here|awake|on|listening|working)|(?:is )?(?:this|it) (?:on|working)|test(?:ing)?(?:[\s,]+(?:test(?:ing)?|1|2|3|one|two|three))*",'I’m here. What do you need?'),
    (r"(?:hey |hi |yo )?how(?:['’]?s it going|['’]?re you| are (?:you|u)|s things)(?: (?:today|going|doing))?",'Good, thanks! What do you need?'),
    (r"(?:ok |okay |cool |great |nice |perfect |awesome |yay )?(?:thanks|thank you|thankyou|thx|ty|cheers|ta)",'Anytime!'),
    (r"(?:good ?night|bye(?: ?bye)?|see (?:you|ya)|cya|later)",'See you!'))]
CHAT=[(re.compile(r"(?i)(?:hu+h?|h+m+|um+|uh+|er+m*|eh+|ah+|oh+|[a-z])"),'I didn’t catch that. What do you need?'),
      (re.compile(r"(?i)(?:(?:lol|haha+|hehe+|wow|omg|nice(?: one| work| job)?|cool|great(?: work| job)?|good (?:job|work|one)|well done|awesome|amazing|perfect|sweet|legend|love (?:it|you|this)|(?:you['’]?re|you are|ur|that['’]?s|this is) (?:so |really |the )?(?:awesome|amazing|great|good|cool|best|nice|perfect|a legend))[\s,!]*)+"),'Glad to help! What’s next?')]
def answer(words,typed=False):
    if typed:
        said=words.strip().rstrip('.!?… ')
        found=next((reply for pattern,reply in CHAT if pattern.fullmatch(said)),None)
        if found:return found
    said=words.strip().rstrip('.!?… ')
    return next((reply for pattern,reply in SAYS if len(said)<=60 and pattern.fullmatch(said)),None)
