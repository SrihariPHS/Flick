"""Serialize cu MCP actions, checking the actual front window before each step."""
import cu3, files, fcntl, json, os, re, subprocess, sys, queue, tempfile, threading, time
from collections import Counter

def guard(app, expected="-"):
    helper=os.path.join(os.path.dirname(os.path.realpath(__file__)), "Foreground")
    try:
        return subprocess.check_output([helper,app,expected],text=True,timeout=4).strip()
    except (OSError,subprocess.SubprocessError):
        return None

def blocked(request, count=0):
    return dict(jsonrpc="2.0", id=request["id"], result=dict(isError=True,content=[
        dict(type="text",text=f"Stopped before step {count+1}. Target window is not in front or changed. Inspect the visible window before continuing. Do not repeat completed steps.")]))

# The controls reject these before doing anything, so state is known.
UNRESOLVED=re.compile(r'(?i)(unknown id|nothing labelled|no menu item|unknown key|unknown step|is disabled|not found in text|'
                      r'is a screen spot|no installed app|no running app|which app|nothing was typed)')

# Steps that can lose content, reach someone or spend money. The host confirms
# these with the user. Model judgement alone has chosen between two drafts.
PREFIX=r"(?i)^(?:yes,? |ok,? |confirm,? |permanently )?"
LOSS=re.compile(PREFIX+r"(?:disable protection|disable security|allow full access|turn off protection|place bet|bet now|cash out|deposit|buy in|leave table|forfeit|delete|erase|remove|uninstall|discard|don[’']t save|move .{0,60}\b(?:trash|bin)\b|"
                r"empty .{0,20}\b(?:trash|bin)\b|(?:pay|buy|purchase|transfer)(?! (?:options|history|methods?|settings|details|guide|help)\b)|"
                r"place (?:your |my )?(?:order|bid)|(?:complete|confirm) (?:your |my |the |this )?(?:purchase|order|payment|booking|bid|transfer)|confirm (?:and|&) (?:pay|buy)|agree (?:and|&) (?:pay|buy|subscribe)|"
                r"(?:close|quit|exit|leave) without saving|clear (?:all )?(?:browsing |your |search )?(?:history|data)|(?:factory )?reset (?:all|this|your|to factory|to default|settings?)|factory reset|revert (?:to|all|changes)|deactivate|close (?:my |your |this )?account|"
                r"forget this|shut down|restart now|revoke|(?:squash and |rebase and )?merge pull request|(?:squash|rebase) and merge|confirm (?:squash and |rebase and )?merge|leave (?:group|server|team|organi[sz]ation))\b"
                # The words that spend or lose something can come anywhere in what a short button says, as in "Check out and pay".
                # A list, a help page or a setting about them is not doing them.
                r"|^(?=(?:\S+\s*){1,5}$)(?!.*\b(?:history|methods?|options|settings|details|guide|tips|help|how|ways|why|about|filters?|search|zoom|changes)\b)(?:.*(?:\b(?:and|then|to|now|my|your)|&) )?(?:"
                r"pay|buy|purchase|donate|subscribe|unsubscribe|top[ -]?up|withdraw|invest|sell|redirect|resign|(?:order|bid|bet) now|(?:make|send) (?:a |the |my |your )?(?:payment|transfer|money|donation)|"
                r"(?:start|begin|get|activate) (?:\w+ ){0,3}(?:trial|membership|subscription)|"
                r"(?:reset|clear|erase|wipe|empty|format) (?:\w+ ){0,2}(?:everything|all|data|disk|drive|phone|computer|mac|pc|device|basket|cart|bag)|wipe|block$)(?=$|\W)"
                # "Cancel" alone closes a box. "Cancel 11:00 with Joan" calls something off.
                r"|^(?:yes,? )?(?:cancel|call off) (?!(?:the |this |my )?(?:changes|search|edit|editing|selection|sync|loading|reply|comment|drag|dialog|recording|renam\w+|and\b|all changes))\S")
# These are ordinary when somebody asked for them and a surprise when nobody did: what the button says, and the words that call for it.
UNASKED=[(re.compile(r'(?i)^(?:'+label+r')\b(?!.*\b(?:history|settings|options|details|help)\b)'),re.compile(r'(?i)\b(?:'+asked+')')) for label,asked in (
    (r'book(?! ?marks?)(?: \w+){0,3}$|reserve|make (?:a |the )?(?:booking|reservation|appointment)','book|reserv|appointment|visit|schedul|arrang|get me|table|ticket|seat|need'),
    (r'check ?out|proceed to (?:checkout|payment)|order','check|buy|order|pay|purchas|get me'),
    (r'sign (?:me )?up|register|enrol|join|apply (?:now|for|online|today)|create (?:an |my )?account','sign|join|regist|enrol|appl|account|get me|need'),
    (r'call|dial|ring|start (?:video |audio )?call|facetime','call|ring|phone|dial|facetime|speak|talk'),
    (r'upgrade|renew|activate','upgrad|renew|updat|activat|extend|card|licen'),
    (r'block(?! (?:quote|style|code|text|element))|unfriend|unfollow|report','block|unfriend|unfollow|report|stop'),
    (r'accept (?!all\b|cookies)(?:\w+ ?){1,3}$|agree to|sign (?:document|contract|agreement)','accept|agree|sign|yes'))]
def unasked(label,words):
    """A press that commits them to something their request never mentioned. Judged only when their words are known."""
    label=label.strip()
    return bool(words and words.strip()) and any(says.search(label) and not calls.search(words) for says,calls in UNASKED)
# Presses that end, turn off, skip or give away something they have now. Harmless when that is what they want, and then they said so. When
# they didn't, a second reader looks before it is pressed. The person isn't asked.
ENDS=re.compile(r"(?i)^(?:stop|pause|end|mute|silence|turn (?:it |this )?off|switch off|disable|disconnect|sign out|log ?out|leave|hang up|eject|decline|reject|dismiss all|unpair|reset|restart|reboot|power off|clear|undo|(?:accept|allow|agree(?: to)?|enable|share) (?:all|everything)|skip|(?:play |go to )?next (?:video|episode|song|track|lecture|chapter|lesson)|play next)\b(?!.*\b(?:settings|options|history|help)\b)")
ENDING=re.compile(r"(?i)\b(?:stop\w*|paus\w*|end\w*|mut(?:e|ed|ing)|silen\w+|quiet\w*|off|disabl\w+|disconnect\w*|sign\w*|log\w*|leav\w+|hang\w*|eject\w*|declin\w+|reject\w*|dismiss\w*|unpair\w*|reset\w*|clear\w*|undo\w*|cancel\w*|clos\w+|quit\w*|shut\w*|kill|kick|empty|again|over|restart\w*|rid|accept\w*|agree\w*|allow\w*|cookies|everything|skip\w*|next)\b")
RESTORING=re.compile(r"(?i)\b(?:back|undo\w*|restor\w+|recover\w*|mistake|accident\w*|did ?n['’]?t mean|wrong (?:thing|one|button)|oops|bring)\b")
SHUTS=re.compile(r"(?i)^(?:close (?:window|tab|all)|(?:quit|exit)(?: (?:app|now))?)$");SHUT_MENU=re.compile(r"(?i)^(?:close(?: window| tab| all)?|quit\b.*)$")
SHUT_KEY=re.compile(r"(?i)^(?:cmd|command|⌘)\s*\+\s*(?:(?:shift|option|alt)\s*\+\s*)?[wq]$")
SHUTTING=re.compile(r"(?i)\b(?:clos\w*|quit\w*|exit\w*|shut\w*)\b")
# "Get rid of that" names nothing in the window, so it is the window. "Get rid of this box" is something in it.
AWAY=re.compile(r"(?i)\b(?:(?:get rid of|dismiss|kill) (?:this|that|it)(?: (?:window|app|thing))?|make (?:this|that|it)(?: (?:window|app|thing))? go away)(?= *(?:$|[.,!?]|please\b|now\b|for me\b|thanks\b|thank you\b))")
NEVER=re.compile(r"(?i)(?:\b(?:not|never|dont|without|instead of)\b|n['’]t\b)[^.,;:!?]*$")
def shutting(words):
    words=words or ''
    return bool(SHUTTING.search(words) or any(not NEVER.search(words[:m.start()]) for m in AWAY.finditer(words)))
# What commits them to something. Asking for one booking says nothing about which button makes it, or whether everything in
# front of it is right yet, so these are looked at even when their words name them.
COMMITS=re.compile(r"(?i)^(?:book|reserve|request|order|place (?:my |the |your )?order|check ?out|print|confirm|apply (?:now|for|to|here|online)|register|enrol|join|sign (?:me )?up|subscribe|schedule|donate|rsvp|accept|agree|approve|call|dial|finish|complete|transfer|renew|upgrade|install|hire|bid|vote)\b(?! (?:to )?(?:all|everything)\b)(?!.*\b(?:settings|options|history|help|details|preview|status|book ?mark|cookies))")
# One press for all of it, when they spoke of one thing. "Show all" only shows.
WHOLE=re.compile(r"(?i)\b(?:all|every(?:thing|one|body)?|entire|whole|both|reset|alles|alle|todos?|todas?|tout|tous|toutes|tutt[oiae])\b")
# What a cookie box offers is weighed by ENDS.
ONLY_SHOWS=re.compile(r"(?i)^(?:all\b|(?:accept|allow|agree(?: to)?|reject|decline|enable|share) all\b|(?:show|see|view|open|list|browse|read|find|search|expand|collapse|select|ver|voir)\b)")
SPOKE_OF_ALL=re.compile(r"(?i)\b(?:all|every\w*|each|entire|whole|lot|both|them|these|those|rest|any\w*|reset\w*|start (?:again|over)|completely)\b")
SMALL={'this','that','your','from','with','now','the','and','for','off','out','session','please','page'}
def unnamed(label,words):
    """"Turn off step sounds" to somebody who wanted the oven off: the deed is theirs, and what it is done to is not."""
    m=re.match(r"(?i)(?:turn (?:it |this )?off|switch off|stop|pause|disable|mute|silence|disconnect|leave|clear|reset|restart|reboot|end|skip|unpair|eject)\s+(.+)",label.strip())
    things=[w for w in re.findall(r"[^\W\d_]{3,}",m[1].lower()) if w not in SMALL] if m else []
    said=(words or '').lower();return bool(things) and not any(w[:max(3,len(w)-2)] in said for w in things)
NAVIGATION_ALL=re.compile(r'(?i)^(?:back|return|go|open|show|view|see|browse|list|next|previous)\b.*\ball\b')
def sweeping(label,words):
    # Navigation labels such as “Back to all people” contain a broad word but
    # do not apply an operation to every item. Keep the broad guard for phrases
    # like “Everything off” and “Pause all boxes”.
    return bool(WHOLE.search(label) and not NAVIGATION_ALL.match(label.strip())
                and not ONLY_SHOWS.match(label.strip()) and not SPOKE_OF_ALL.search(words or ''))

def closing(what):
    """Whether this shuts the window they are in. Nobody has to look to know they never asked for that."""
    return bool(SHUTS.match(what or '') or SHUT_MENU.match(what or '') or what=='Close the window')

def closes_page(step,view,words):
    """The system's close button can be listed right after a dialog inside a page."""
    if '# a dialog is open on the page' not in view:return False
    if SHUTTING.search(words) and re.search(r'(?i)\b(?:window|tab|app|browser|quit|exit)\b',words):return False
    on=pressed(step)
    return bool(SHUT_KEY.match(str(step.get('key','')).strip()) or
                SHUT_MENU.match(str(step.get('menu','')).rpartition('>')[2].strip()) or
                isinstance(on,str) and re.search(r'(?m)^[ \t]*'+re.escape(on)+r' (?:AX)?Button "[^"\n]*" \(window control\)',view))
# Buttons that only show something, which is how a question gets its answer.
LOOKS=re.compile(r"(?i)\b(?:home|page|next|prev\w*|back|more|less|show|view|see|open|details?|info|menu|options|settings|search|find|expand|collapse|go|filter|sort|list|tabs?|read|play|help|history|check|refresh|reload|try again|retry|look up|get|calculate|track|translate|close|ok|okay|got it|no thanks|not now|later|dismiss|reject|decline|don['’]t allow|cookies|cancel)\b|^\W*\d*\W*$|^(?:zero|one|two|three|four|five|six|seven|eight|nine|decimal(?: separator)?|point|plus|add|minus|subtract|times|multiply(?: by)?|divide(?: by)?|equals?|per ?cent|all clear|positive negative|square root|square)$")
# Asked only to find something out, a press that starts with one of these changes something. Any other name, such as Brakes or
# Opening times, is a heading that opens, and a second look at each of those takes longer than finding the answer.
CHANGES=re.compile(r"(?i)^(?:\+|(?:accept|activate|add|agree|allow|answer|apply|approve|archive|arrive|assign|attach|begin|bid|block|book|borrow|boost|call|change|charge|choose|claim|clear|clone|collect|combine|complete|confirm|connect|convert|copy|create|deactivate|delete|deliver|deny|disable|disconnect|donate|download|draw|duplicate|edit|eject|empty|enable|end|enrol|enroll|enter|erase|extend|favourite|favorite|file|finish|fix|flag|follow|forward|freeze|give|grant|hide|hold|ignore|import|export|include|increase|decrease|insert|install|invite|join|keep|launch|leave|lend|like|link|lock|lower|make|mark|merge|message|move|mute|order|park|pause|pay|pick|pin|place|post|postpone|print|publish|put|raise|rate|reactivate|record|recover|redeem|register|remind|remove|rename|renew|rent|reorder|repeat|replace|reply|report|request|reschedule|reserve|reset|resend|restart|restore|resume|retire|return|revoke|run|save|schedule|send|set|share|sign|silence|skip|snooze|split|start|stop|submit|subscribe|swap|switch|sync|take|tick|transfer|trash|turn|undo|unlock|unpin|unsubscribe|update|upgrade|upload|use|vote|wipe|withdraw|write|yes)\b)")
def strip(view,target):
    """The row of switches this one stands in, as {id: whether it is on}."""
    lines=[re.match(r'\s*(e\d+) (?:AX)?Toggle\b[^"\n]*"[^"\n]*"[^"\n]*?\b(on|off)\b',l) for l in view.splitlines()]
    at=next((i for i,m in enumerate(lines) if m and m[1]==target),None)
    if at is None:return {}
    a=b=at
    while a and lines[a-1]:a-=1
    while b+1<len(lines) and lines[b+1]:b+=1
    return {m[1]:m[2]=='on' for m in lines[a:b+1]}
def one_of_a_strip(view,target):
    """Whether this is an unchosen button in a row of buttons of which exactly one is on, such as Details | Parts | History.
    Pressing it chooses it. Nothing that was on by itself goes off, so it isn't a switch to be careful with."""
    if not isinstance(target,str):return False
    row=strip(view,target)
    return row.get(target) is False and sum(row.values())==1
def a_day(label):
    """A day in a calendar, such as "Sunday 3 January 2027". Nobody who says "a week from today" speaks its name."""
    words=re.findall(r"[^\W\d_]+",label.casefold())
    return (any(witness.MONTH.fullmatch(w) for w in words) and bool(re.search(r'\d',label))
        and all(witness.MONTH.fullmatch(w) or witness.WEEKDAY.fullmatch(w) or w in ('st','nd','rd','th','of','the','today','selected','available','mon','tue','tues','wed','thu','thur','thurs','fri','sat','sun') for w in words))
def a_tab(view,target):
    """One of a row of tabs. Pressing it only shows its page, whatever it is called: "Schedule", "Orders", "Send money"."""
    if not isinstance(target,str):return False
    inside=False
    for line in (view or '').splitlines():
        if re.search(r'\bTabGroup\b',line):inside=True;continue
        tab=re.match(r'\s*(e\d+)(?:c\d+)? (?:AX)?(?:RadioButton|Tab)\b',line)
        if not tab:inside=False
        elif inside and tab[1]==target:return True
    return False
def beyond(role,label,words):
    """A press that answers no question, or a switch they never named. Somebody else looks first, since it may be a guess."""
    if role=='Toggle' and a_day(label):return False
    said=(words or '').lower();things=[w for w in re.findall(r'[^\W\d_]{3,}',label.lower()) if w not in SMALL]
    if role in('Switch','Toggle'):return bool(things) and not SPOKE_OF_ALL.search(said) and not any(w[:max(3,len(w)-2)] in said for w in things)
    if role!='Button' or not things or LOOKS.search(label) or not CHANGES.search(label.strip()):return False
    import live
    return live.wants_answer(words) and not live.MAKES.search(words) and not re.search(r'(?i)\b(?:can|could|will|would) (?:you|u)\b',words)
DOES=re.compile(r"(?i)^(?:move|remove|mark|assign|archive|pause|mute|cancel|complete|finish|approve|decline|book|reserve|renew|lend|return|pin|rename|copy|duplicate|swap|transfer|merge|promote|lock|freeze|snooze|skip)\b")
BEGINS=re.compile(r"(?i)^(?:start|begin|record|call|dial|join)\b")
def stranger(label,words):
    """A press that does something to a thing they never spoke of, or starts something they never asked to be started."""
    said=re.findall(r'[^\W_]+',(words or '').casefold());names=[w for w in re.findall(r'[^\W\d_]{3,}',label.casefold()) if w not in SMALL]
    if BEGINS.match(label.strip()):return not any(witness.spoken_of(w,said) for w in names[:1]) and not re.search(r'(?i)\b(?:play|run|do|go|open|launch|record|phone|ring)\b',words or '')
    things=[w for w in names[1:] if w not in ('down','left','right','item','items','selected','selection','changes','order','basket','cart','top','bottom','done','complete','completed','finished','read','unread','paid','sent','favourite','favorite','one')]
    return bool(DOES.match(label.strip()) and things) and not any(witness.spoken_of(w,said) for w in things)
def ending(step,seen,words,view=''):
    """The name of what a step does, when somebody else should look at it first: a press that commits them to something, one
    that stops or switches off what they never spoke of, shutting the window they are in, or emptying a field."""
    if not isinstance(step,dict) or not (words or '').strip():return None
    if 'set' in step and isinstance(step['set'],str) and (known:=seen.get(step['set'])) and beyond(known[0],known[1],words) and known[0]!='Button':return known[1]
    if isinstance(step.get('set'),str) and witness.half_read(view,step['set'],words):return seen.get(step['set'],('',''))[1]
    if 'set' in step:
        # A whole text is looked after by `Written`. This is for one field among others.
        row=not str(step.get('value','')).strip() and not REWRITES.search(words) and re.search(r'(?m)^[ \t]*'+re.escape(str(step['set']))+r' (?:AX)?(?:TextField|ComboBox)\b[^"\n]*"([^"\n]*)" = "([^"\n]*\S[^"\n]*)"',view)
        return f'Empty {row[1]}, which says {row[2][:60]}' if row and not re.search(r'(?i)search|filter',row[1]) else None
    target=pressed(step) if 'right_click' not in step else None
    if a_tab(view,target) or one_of_a_strip(view,target):return None
    # A spot goes by the control the host found under it, and has no name when there was none.
    if isinstance(target,list):target=tuple(target)
    label=seen.get(target,('',target if isinstance(target,str) else ''))[1] or ''
    menu=str(step.get('menu') or '').rpartition('>')[2].strip()
    shut=label.strip() if SHUTS.match(label.strip()) else menu if SHUT_MENU.match(menu) else 'Close the window' if SHUT_KEY.match(str(step.get('key') or '').strip()) else ''
    if shut:return None if shutting(words) else shut
    # Past an advert is on the way to whatever they want.
    if re.fullmatch(r'(?i)skip(?: (?:the )?(?:ads?|adverts?|advertisement))?',label.strip()) and re.search(r'(?i)\b(?:sponsored|advert\w*|my ad cent(?:re|er)|why this ad|ad \d+ of \d+)\b',view):return None
    # Undo gives back what was lost, which is just what they are asking for.
    if re.match(r'(?i)(?:undo|restore|put back|bring back)\b',label.strip()) and RESTORING.search(words):return None
    # A link called "Book now" only leads to where booking starts. Once something is filled in, it may be what makes it.
    if (seen.get(target,('',))[0] or '')=='Link' and re.match(r'(?i)(?:book|reserve|order|apply|register|enrol|join|sign (?:me )?up|subscribe|donate|schedule|rsvp|hire|bid)\b',label.strip()) and not re.search(r'(?m)^[ \t]*e\d+ (?:AX)?(?:TextField|TextArea)\b(?![^\n]*(?:[Aa]ddress and search|smart search|[Ss]earch))[^"\n]*"[^"\n]*" = "[^"\n]+"',view):return None
    # With several alike, that they spoke of ending something does not say which.
    return label if COMMITS.match(label.strip()) and (seen.get(target,('',))[0] or '') not in ('TextField','TextArea','PopUpButton','ComboBox','CheckBox','Tab','StaticText','Text','Heading') or ENDS.match(label.strip()) and (not ENDING.search(words) or witness.place(view,target) or unnamed(label,words)) or (seen.get(target,('Button',))[0] or 'Button') in PRESSABLE and sweeping(label,words) or witness.one_of_several(view,target) or witness.half_read(view,target,words) or beyond('Button' if one_of_a_strip(view,target) else seen.get(target,('',))[0],label.strip(),words) else None
REACH=re.compile(PREFIX+r"(?:send|submit|publish|post|schedule send|tweet|confirm (?:and|&) (?:send|submit|post|publish)|(?:hand|turn) (?:it |this |them )?in)\b")
# Interpret intent separately from the approval required at dispatch.
# Only as something to do: "message Sam", "start a new chat". A chat, message or
# email that is merely named ("open this chat", "read my messages") is not.
ASKED=re.compile(r"(?i)(?<!this )(?<!that )(?<!the )(?<!my )(?<!an )(?<!a )(?<!your )(?<!last )(?<!new )(?<!open )(?<!read )(?<!of )\b(?:message|text|e-?mail|tell|ask)\s+(?!chat|thread|app|from|window|list|box|field|on\b|in\b|is\b|and\b|that\b|it\b)\w"
                 r"|\b(?:reply|respond)\b|\b(?:start|begin|create|make|launch|kick off)\b.{0,30}\b(?:thread|chat|agent)\b|\bprompt\b")
SENDING=re.compile(r"(?i)\b(?:send|submit|publish|post)(?:ing)?\b")
WITHHELD=re.compile(r"(?i)\b(?:don[’']?t|do not|not|never|without|before|no)\s+(?!forget|hesitate)(?:\w+\s+){0,5}?(?:send|submit|publish|post)(?:ing)?\b")
WRITING=re.compile(r"(?i)\b(?:draft|compose|prepare|write)\b")
def sending(words):
    """Did the user ask for something to go out, or only for it to be written?"""
    if WITHHELD.search(words):return False
    return bool(SENDING.search(words) or ASKED.search(words) and not (WRITING.search(words) and not re.search(r"(?i)\b(?:thread|chat|prompt|agent)\b",words)))

# "Yes" says nothing by itself. What it agrees to is in the question above it.
# What the engine behind other windows stops before by itself, whichever way a step gets there.
STOP=(LOSS.pattern+'|'+REACH.pattern).replace('(?i)','')+'|'+words_abroad.ACTS
ABROAD=re.compile('(?i)'+words_abroad.ACTS)
AGREE=re.compile(r"(?i)^(?:yes|ok|okay|continue|confirm|proceed|replace|overwrite|clear|reset|restart|quit|leave|turn off|disable|sign out|log out|unpair|reload)(?: (?:all|to all|anyway|file|files|it|them|now|page|site))?$")
REPLACE=re.compile(r"(?i)^(?:replace|overwrite)\b")
LOSING=re.compile(r'(?i)already exists|\bcan(?:[’\']t|not) be undone|\bcan[’\']t undo|\b(?:replace|overwrite|delete|erase|discard|remove|permanently|empty|lose)\b[^"]*\?|changes you made may not be saved|unsaved changes|\bwill be lost\b|restart your (?:mac|pc|computer)')
def agreed(label,view):
    """The question an agreeing button answers, when saying yes to it loses something."""
    if not AGREE.match(label.strip()):return None
    boxed=re.search(r'(?m)^# window .*(?:modal|sheet open)',view)
    for line in view.splitlines():
        # What a control is called, or what a document says, is not the question.
        found=re.match(r'^\s*[et]\d+ (?:AX)?(?:StaticText|Text|Heading)\b[^"]*"(.*)"',line)
        if found and LOSING.search(found[1]) and (boxed or REPLACE.match(label.strip())):return f'{label.strip()}: {found[1][:80]}'
    return None

TAKEN=re.compile(r'(?i)^(?:yes,? |ok,? |confirm,? )?(?:(?:delete|remove|erase|clear)\b|move .{0,60}\b(?:trash|bin)\b)')
FOREVER=re.compile(r'(?i)\b(?:permanent\w*|immediately|forever|all|everything|empty|account|history|data|members?|users?|access|friends?|contacts?|repositor\w+|project|server|database|backups?|events?|meetings?|subscription|order|booking)\b')
WARNS=re.compile(r'(?i)permanently|immediately|\bcan(?:[’\']t|not) be undone|\bcan[’\']t undo|\bfor everyone\b')
CONSENT=re.compile(r'(?:^|[.,;!?]\s*|\b(?:and|then|please|to|you|just|also)\s+)(?:delete|remove|erase|trash|get rid of|throw (?:away|out)|clear(?: out)?)\s+([^.,;!?]+)')
FILLER={'the','a','an','my','this','that','it','these','those','from','to','of','for','please','one','out','away'}
def consented(label,controls,words):
    """Whether they asked for this very removal: a removal verb aimed at something, and everything they named stands in the
    control's own label or in the words just before it. Two alike, or nothing to tell it by, is no consent."""
    said=CONSENT.search(re.sub(r'"[^"]*"|“[^”]*”',' ',words).lower())
    if not said:return False
    named=[];each=re.findall(r'[^\W_]+',said[1])
    for i,w in enumerate(each):
        if w in ('in','on','and','then','so','because','but') or w=='from' and each[i+1:i+2] and each[i+1] in ('the','my','this','that'):break
        if w not in FILLER:named.append(w.rstrip('s'))
    mine=[i for i,(role,name) in enumerate(controls) if role in PRESSABLE and name==label.casefold()]
    if not named or len(mine)>1:return False
    near=[label]
    if mine:
        for role,name in reversed(controls[:mine[0]][-3:]):
            if role in PRESSABLE:break
            near.append(name)
    have={w.rstrip('s') for w in re.findall(r'[^\W_]+',' '.join(near).lower())}
    return all(w in have for w in named)
REFUSED=re.compile(r'(?i)\b(?:don[’\']?t|do not|never|without)\s+(?:\w+\s+){0,3}(?:delet|remov|eras|clear|trash)')
TEXT_APPS=re.compile(r'(?i)^(?:textedit|notes|microsoft word|visual studio code|code|sublime text)\b')
def undoable(label,view,words='',app=''):
    """A removal that needs no question under automatic access. It takes a reason: they asked for it and one control fits,
    it is text where undo works, it goes to the Trash, or the screen offers to undo it. What is gone for good, holds
    everything, takes something from other people or comes with a warning still asks. Windows has a twin in safety.rs."""
    label=label.strip()
    if not TAKEN.match(label) or FOREVER.search(label):return False
    if any(WARNS.search(found[1]) for line in view.splitlines()
           for found in [re.match(r'^\s*[et]\d+ (?:AX)?(?:StaticText|Text|Heading)\b[^"]*"(.*)"',line)] if found):return False
    controls=[(found[2],found[3].strip().casefold()) for line in view.splitlines() for found in [CONTROL.match(line.strip())] if found]
    if consented(label,controls,words) and not REFUSED.search(words):return True
    return bool(TEXT_APPS.match(app) or app.casefold() in ('finder','file explorer','explorer') or 'trash' in label.casefold()
                or any(role=='Button' and name in ('undo','restore') for role,name in controls))

CONTROL=re.compile(r'^(e\d+) (\w+)(?:\[[^\]]*\])?[^"]*"([^"]*)"')
PRESSABLE=('Button','MenuItem','MenuButton','Link')
PERSON_NAME=re.compile(r'(?i)\b(Mrs|Mr|Ms|Miss|Dr|Sir|Prof)\s+([A-Za-z][A-Za-z’\'-]*(?:\s+[A-Za-z][A-Za-z’\'-]*){1,3})\b')
def ambiguous_person(view,on,words):
    """Stop a named-person action when duplicate titled surnames are ambiguous."""
    line=next((row for row in (view or '').splitlines()
               if re.match(r'^\s*'+re.escape(str(on))+r'\s',row)), '')
    target=PERSON_NAME.search(line)
    if not target:return ''
    title=target[1].casefold();tokens=target[2].split();surname=tokens[-1].casefold()
    candidates=[]
    for row in (view or '').splitlines():
        for match in PERSON_NAME.finditer(row):
            if match[1].casefold()==title and match[2].split()[-1].casefold()==surname:
                full=' '.join(match[2].split())
                if full not in candidates:candidates.append(full)
    if len(candidates)<2:return ''
    asked=(words or '').casefold()
    distinctive=[token.casefold() for token in tokens[:-1] if len(token)>2]
    if any(re.search(r'(?<![a-z])'+re.escape(token)+r'(?![a-z])',asked) for token in distinctive):return ''
    return f'Ambiguous person target {on}: '+', '.join(candidates)+'. The request names only '+target[1]+' '+surname+'. Ask which person before changing anything.'
CHOOSERS=('PopUpButton','MenuButton')
PRESSES=('click','double_click','right_click')
def pressed(step):
    """What a step presses, however it presses it."""
    return next((step[k] for k in PRESSES if k in step),None)

FLAGS=dict(cmd='cmd',command='cmd',super='cmd',super_l='cmd',meta='cmd',ctrl='ctrl',control='ctrl',control_l='ctrl',alt='alt',opt='alt',option='alt',alt_l='alt',shift='shift',shift_l='shift',fn='fn')
NAMES={'enter':'return','\n':'return','\r':'return','⏎':'return','↩':'return','backspace':'delete','esc':'escape',' ':'space'}
def keys(step):
    """The keys a step presses, each written one way however the model wrote it."""
    said=step.get('key')
    if not isinstance(said,str) or not said:return []
    if not said.strip():return ['return' if re.search(r'[\r\n]',said) else 'space']
    out=[]
    for combo in re.sub(r'[\r\n]+',' return ',re.sub(r' *\+ *','+',said.lower())).split():
        parts=[p for p in combo.split('+') if p];held={FLAGS[p] for p in parts if p in FLAGS};name=next((p for p in reversed(parts) if p not in FLAGS),'')
        out.append('+'.join([f for f in ('cmd','ctrl','alt','shift','fn') if f in held]+[NAMES.get(name,name)]))
    return out

# A box whose words go to somebody when Return is pressed in it.
CHAT=re.compile(r'(?i)message|reply|comment|'+words_abroad.MESSAGE)
SENDER=re.compile(PREFIX+r'send(?:\W*$|\W+(?:message|reply|now|it|text)\b|\W*[(⌘⏎↩↵])|'+words_abroad.SENDS)
# In a letter or a form Return only starts a new line. It has a line for what it is about or who it is from, or its box is called the body.
LETTER=re.compile(r'(?im)^\s*e\d+ (?:AX)?(?:TextField|ComboBox)\b[^"\n]*"(?:your |full |first )*(?:subject|name|e-?mail|phone|betreff|asunto|assunto|objet|oggetto|onderwerp|temat|konu|nombre|nom|nome|naam|тема|имя|主题|主旨|件名|姓名|名前|제목|이름)\b|^# focus: [^"\n]*"[^"\n]*\bbody\b')
def line_end(step):
    """Whether a step types a line end, which is Return pressed."""
    return isinstance(step.get('type'),str) and bool(re.search(r'[\r\n⏎]',step['type']))
def sends_line(focus,view):
    """Whether a line end in the box that has the keys would send what is in it. A box can be called anything, so a button
    beside it that sends counts as well."""
    if not re.search(r'Text(?:Field|Area)|ComboBox',focus) or re.search(r'(?i)"[^"]*\b(?:search|find|filter)\b',focus) or LETTER.search(view):return False
    return bool(CHAT.search(focus)) or any(m[2] in PRESSABLE and SENDER.search(m[3].strip()) for m in map(CONTROL.match,view.splitlines()) if m)
def consequence(args,seen,view,utterance="",said=None):
    """Name the first step needing the user's confirmation, or return None."""
    return private_fill(args) or consequential(args,seen,view,utterance,said)
def private_fill(args):
    """Saved details about to go into an app they were not yet agreed for in this request. What is on screen never decides that."""
    steps=args.get('steps') if isinstance(args,dict) else None
    if not isinstance(steps,list) or '{me.' not in json.dumps(steps).lower():return None
    import person
    app=str(args.get('app') or '').casefold()
    return None if all((app,n) in person.OPEN if app else any(n==o for _,o in person.OPEN) for n in person.named(json.dumps(steps))) else person.FILL
def consequential(args,seen,view,utterance="",said=None):
    def risky(label,pressed=False):return bool(LOSS.search(label.strip()) or REACH.search(label.strip()) or ABROAD.search(label.strip())) or pressed and unasked(label,utterance)
    focus=next((line for line in view.splitlines() if line.startswith('# focus:')),'')
    for step in args.get('steps') or []:
        if not isinstance(step,dict):continue
        # The engine has stopped before this very step, so what it presses is known.
        known=next((seen['held',k,v][1] for k,v in step.items() if isinstance(v,str) and ('held',k,v) in seen),None)
        if known:return known
        if 'drag' in step and re.search(r'(?i)\b(?:trash|delete|remove|send|upload|share|publish|discard|pay|buy)\b',utterance or ''):return 'Drag to a consequential destination'
        if line_end(step):
            box=focus
            if isinstance(step.get('into'),str):
                role,label=seen.get(step['into']) or next((c for c in seen.values() if c[1].casefold()==step['into'].strip().casefold()),('TextArea',step['into']))
                box=f'# focus: {role} "{label}"'
            if sends_line(box,'\n'.join([*(l for l in view.splitlines() if l!=focus),box])):return 'Press Return to send'
        # A right click only opens a menu. The item chosen from it is judged on its own.
        target=pressed(step) if 'right_click' not in step else None
        # Screen points are named by the host before they get here (see Desktop.aim).
        if isinstance(target,list) and tuple(target) in seen:
            role,label=seen[tuple(target)]
            if role in PRESSABLE and (risky(label,role!='Link') or agreed(label,view)):return agreed(label,view) or label
        if isinstance(target,str):
            # By its name. A drop-down called “Pay with” only opens, and a button of that name may well pay.
            role,label=seen.get(target) or next((c for c in sorted(seen.values(),key=lambda c:c[0] not in PRESSABLE) if c[1].strip().casefold()==target.strip().casefold()),('Button',target))
            if role in PRESSABLE and (risky(label,role!='Link') or agreed(label,view)):return agreed(label,view) or label
            # Part of a name finds the control too: "Everything" would press "Delete Everything".
            if target not in seen and target.strip() and not any(c[1].casefold()==target.casefold() for c in seen.values()):
                for role,label in seen.values():
                    if role in PRESSABLE and target.casefold() in label.casefold() and risky(label):return label
        # Choosing from a pop-up presses that option, as "Actions" > "Delete" would.
        if isinstance(step.get('set'),str) and isinstance(step.get('value'),str) and risky(step['value'].strip()):
            name=step['set'];known=[seen[name]] if name in seen else [c for c in seen.values() if c[1].casefold()==name.casefold()]
            if not known or any(role in CHOOSERS for role,_ in known):return step['value'].strip()
        if isinstance(step.get('menu'),str):
            label=step['menu'].split('>')[-1].strip()
            if risky(label):return label
        pushed=keys(step)
        if 'cmd+delete' in pushed and not re.search(r'Text(?:Field|Area)|SearchField|ComboBox',focus):
            return 'Delete the selection'
        if 'cmd+return' in pushed:return 'Press Command-Return'
        if 'cmd+shift+d' in pushed and 'mail' in args.get('app','').lower():return 'Send mail'
        if 'return' in pushed:
            if CHAT.search(focus) or sends_line(focus,view):return 'Press Return to send'
            if re.search(r'(?m)^# window .*(?:modal|sheet open)',view):
                for line in view.splitlines():
                    found=CONTROL.match(line)
                    if found and found[2]=='Button' and (risky(found[3]) or agreed(found[3],view)):return agreed(found[3],view) or found[3]
    return None

STAYS=re.compile(r'(?:(?:cmd|ctrl|alt|shift)\+)*(?:a|left|right|up|down|home|end|delete|forwarddelete)')
def stays(step):
    """Whether a step leaves the keys going to the box they already go to."""
    if set(step)=={'type'}:return not line_end(step)
    return set(step)=={'key'} and bool(keys(step)) and all(STAYS.fullmatch(k) for k in keys(step))
def portion(steps,consequential):
    """How many steps may run together. One that needs the user's agreement runs
    alone, so one Allow never covers another. So does Return, pressed or typed, which is
    judged by what has focus when it is pressed, a row selection, and a "Yes" to a question
    that may only be about to come up. Typed after steps that leave the keys where they were,
    it has been judged already and only ends the batch: everything selected, then a list typed over it."""
    for i,step in enumerate(steps):
        if not isinstance(step,dict):continue
        if i and line_end(step) and not consequential(step) and all(isinstance(s,dict) and stays(s) for s in steps[:i]):return i+1
        if 'selectRow' in step or 'return' in keys(step) or line_end(step) or consequential(step):return i or 1
        if isinstance(pressed(step),str) and AGREE.match(pressed(step).strip()):return i or 1
    return len(steps)

def message(request,text):
    return dict(jsonrpc='2.0',id=request['id'],result=dict(content=[dict(type='text',text=text)]))

WORD=re.compile(r'^(e\d+) StaticText = "([^"]{1,40})"( \(off-screen\))?$')
def passages(text):
    """Join runs of single words into the sentence a person sees.

    Pages often expose each word as its own element. Read one per line, a
    paragraph looks like a list and gets worked through a few words at a time.
    """
    out,run=[],[]
    def flush():
        # A progress counter beside a passage is not part of it.
        while run and re.match(r'^\d+\s*/\s*\d+$',run[0][2]):out.append(run.pop(0)[0])
        if len(run)<4:out.extend(part[0] for part in run)
        else:out.append(f'{run[0][1]}..{run[-1][1]} text run ({len(run)} parts) = "'+' '.join(part[2] for part in run)+'"'+run[0][3])
        run.clear()
    for line in text.split('\n'):
        found=WORD.match(line)
        if found:
            away=found[3] or ''
            if run and run[-1][3]!=away:flush()
            run.append((line,found[1],found[2],away))
        else:
            flush();out.append(line)
    flush()
    return '\n'.join(out)

OTHERS='# other windows (state all:true to read): '
def annotate(reply):
    for item in (reply or {}).get('result',{}).get('content',[]):
        if item.get('type')=='text':
            item['text']=passages(item['text']).replace(OTHERS,'# other windows ALREADY OPEN (switch with {menu:"Window > title"}, '
                                              'do not open another copy; state all:true reads them): ')
    return reply

def failed(reply):
    return 'error' in reply or bool(reply['result'].get('isError'))

def window_titles(text):
    shown,others=[],[]
    for line in text.splitlines():
        if line.startswith('# window "'):shown.append(line[10:].partition('"')[0])
        elif line.startswith('# other windows'):others+=re.findall(r'"([^"]*)"',line.partition('): ')[2])
    return shown+others

ANOTHER=re.compile(r"(?i)\b(?:another|second|2nd|new|cop(?:y|ies)|duplicate\w*|twice|two|both|again|extra|side by side|separate\w*)\b")
def already_open(step,view,words):
    """The step that brings forward the window a press would only open a second time, or None. Only when one other
    window goes by exactly the name on the button, and they did not ask for one more."""
    aim=pressed(step) if isinstance(step,dict) and 'right_click' not in step else None
    if not isinstance(aim,str):return None
    row=re.search(r'(?m)^[ \t]*'+re.escape(aim)+r' (?:AX)?(?:Button|Link)\b[^"\n]*"(?:open|show|view) ([^"\n]+)"(?![^\n]*\bdisabled\b)',view,re.I)
    if not row:return None
    others=[t for line in view.splitlines() if line.startswith('# other windows') for t in re.findall(r'"([^"]*)"',line.partition('): ')[2])]
    same=[t for t in others if t.strip().casefold()==row[1].strip().casefold()]
    # "New York Times" is a name, not a wish for a new one.
    if len(same)!=1 or ANOTHER.search(re.sub(re.escape(same[0].strip()),' ',words or '',flags=re.I)):return None
    return dict(menu='Window > '+same[0])

def window_change(before,after,moved):
    """State what happened to the windows. Two windows can look identical, so a
    reader comparing text alone can repeat a close that already worked."""
    closed,opened=Counter(before)-Counter(after),Counter(after)-Counter(before)
    def names(group):return ', '.join('"'+t+'"' for t in group.elements())
    if not moved and len(before)==len(after):return ''
    parts=[]
    if len(after)<len(before):parts.append(f'{len(before)-len(after)} window closed'+(': '+names(closed) if closed else ''))
    elif len(after)>len(before):parts.append(f'{len(after)-len(before)} window opened'+(': '+names(opened) if opened else ''))
    if not after:parts.append('no windows remain')
    elif moved and len(after)<len(before):
        parts.append('"'+after[0]+'", which was already open behind it, is now in front and was not touched')
    elif moved:parts.append('"'+after[0]+'" is now in front')
    note='# change since the last read: '+'; '.join(parts)+f'. {len(after)} open now.'
    copies=[t for t in opened if t and t in before]
    if copies:note+=' "'+copies[0]+'" was ALREADY open, so this is a second copy. Unless a second copy was requested, close this new one and use the first.'
    return note

def current(request,call,app,windows,note='',menu=()):
    """Adopt whichever window of this app is in front now and read it.

    Closing a window, opening one or raising a dialog is an ordinary result of an
    action. Only another application coming to the front counts as lost focus.
    """
    args=dict(app=app)
    if request.get('params',{}).get('arguments',{}).get('quickRead'):args['quickRead']=True
    read=dict(request,params=dict(name='state',arguments=args))
    for _ in range(3):
        token=guard(app,'now')
        if not token:return None
        after=call(read)
        if guard(app,'now')==token:
            previous,titles=windows.get(app),windows.get((app,'titles'))
            windows[app]=token
            if not failed(after):
                if menu:
                    for item in after['result']['content']:
                        if item.get('type')=='text':item['text']=cu3.with_menu(item['text'],menu)
                windows[app,'titles']=window_titles(state_text(after))
                if previous and titles is not None:
                    change=window_change(titles,windows[app,'titles'],previous!=token)
                    note='\n'.join(filter(None,(note,change)))
            if failed(after) or not note:return after
            return message(request,note+'\nFresh state:\n'+state_text(after))
    return None

def row_cells(text):
    """Map the ID of a visible label, or of a cell that is one, to its table cell. Never by label alone."""
    cells={}
    parent=None
    for line in text.splitlines():
        match=re.match(r'^(e\d+) (\w+)\[(r\d+,c\d+)\](.*)$',line)
        if not match:
            parent=None
            continue
        element,role,position,extra=match.groups()
        if role=='Cell':
            parent=None if '(disabled)' in extra else (element,position)
            # A cell that is only a text is one line and answers for itself.
            if parent and extra.startswith(' = "'):cells[element]=element;parent=None
        elif parent and parent[1]==position and role=='StaticText' and '(disabled)' not in extra:
            cells[element]=parent[0]
        else:
            parent=None
    return cells

def state_text(reply):
    return '\n'.join(item.get('text','') for item in reply.get('result',{}).get('content',[])
                     if item.get('type')=='text')

def observation(text):
    # Detail panels and action buttons frequently follow long sidebars.
    return shortened(text)

def selection_error(request):
    return dict(jsonrpc='2.0',id=request['id'],result=dict(isError=True,content=[
        dict(type='text',text='No selection made. Inspect fresh state and choose a visible StaticText ID inside a Cell. Use selectRow as a single step.')]))

def behind(request,call,windows,held=lambda:False):
    """Work in an app that stays behind the user's own. Nothing is brought forward.

    The controls reach a background app by element, menu or key. A screen point
    would land on whatever covers it, so points are refused here.
    """
    params=request['params'];name=params['name'];args=params.get('arguments',{});app=args.get('app')
    def read():return call(dict(request,params=dict(name='state',arguments=dict(app=app))))
    def adopt(reply,note=''):
        if failed(reply):return reply
        text=state_text(reply);before,after=windows.get((app,'titles')),window_titles(text)
        windows[app,'titles']=after
        change=window_change(before,after,before[:1]!=after[:1]) if before is not None else ''
        note='\n'.join(filter(None,(note,change)))
        return message(request,note+'\nFresh state:\n'+text) if note else reply
    if name=='open':
        reply=call(dict(request,params=dict(params,arguments=dict(args,behind=True))))
        if failed(reply) and UNRESOLVED.search(state_text(reply)):
            return message(request,'Nothing opened. '+state_text(reply)+' Use apps or the full application name.')
        if not failed(reply):windows[app,'titles']=window_titles(state_text(reply))
        return reply
    if name!='act':
        reply=call(request)
        if name=='state' and not failed(reply) and not args.get('find') and not args.get('menu'):
            windows[app,'titles']=window_titles(state_text(reply))
        return reply
    steps=args.get('steps')
    if not isinstance(steps,list) or not steps:return call(request)
    if (app,'titles') not in windows:
        first=read()
        if not failed(first):windows[app,'titles']=window_titles(state_text(first))
    total,notes=len(steps),[]
    for i,step in enumerate(steps):
        if i and held():return adopt(read(),f'{i} of {total} steps ran, then the user started speaking. The rest did not run yet.')
        if isinstance(step,dict) and ('focus' in step or any(isinstance(step.get(k),list) for k in (*PRESSES,'scroll','drag'))):
            return adopt(read(),f'{i} of {total} steps ran. Step {i+1} could not run: the app stays in the background, where only control IDs, labels, menus and keys work. It had no effect.')
        if isinstance(step,dict) and 'selectRow' in step:
            cell=row_cells(state_text(read())).get(step['selectRow'])
            if not cell:return selection_error(request)
            step=dict(click=cell)
        reply=call(dict(request,params=dict(params,arguments=dict(args,steps=[step],behind=True))))
        reason=state_text(reply)
        if failed(reply):
            if not UNRESOLVED.search(reason.partition('\n')[0]):return reply
            return adopt(read(),f'{i} of {total} steps ran. Step {i+1} could not run: '+reason.partition('\n')[0][:200]+'. It had no effect.')
        if 'ignored that click in the background' in reason:
            return adopt(read(),f'{i} of {total} steps ran. Step {i+1} could not run: this control ignores clicks while its app is behind. Use its menu, a key or another control. It had no effect.')
        if i+1<total:
            now=read()
            if not failed(now) and window_titles(state_text(now))!=windows.get((app,'titles')):
                return adopt(now,f'{i+1} of {total} steps ran, then the window changed. The rest did not run. Continue from this state.')
    return adopt(read())

def dispatch(request, call, background=False, windows=None, held=lambda:False, new=None):
    """One request. With `new`, cu-core 3 reads and acts, and `call` only draws and takes pictures."""
    look=new.look if new else call
    method=request.get("method")
    if method=="tools/list":
        reply=call(request)
        for tool in reply.get("result",{}).get("tools",[]):
            if tool["name"]=="act" and new:tool["description"]=cu3.ACT
            elif tool["name"]=="act":
                tool["description"]="Run actions on the visible front window. Focus changes stop the batch. Returns fresh window state after the last step. To select a list item use a single {selectRow:\"eN\"} step with its StaticText ID, which resolves the enclosing Cell and returns fresh state. Steps:"+tool["description"].partition("Steps:")[2]
        return reply
    if method!="tools/call":return call(request)
    if windows is None:windows={}
    if background:
        if request['params']['name']=='screenshot':return blocked(request)
        return behind(request,call,windows,held)
    params=request["params"]
    name=params["name"]
    args=params.get("arguments",{})
    app=args.get("app")
    if name=="apps" or (name=="screenshot" and not app):return call(request)
    if not app:return blocked(request)
    if name=="open":
        reply=look(request)
        if failed(reply):
            if UNRESOLVED.search(state_text(reply)):
                return message(request,'Nothing opened. '+state_text(reply)+' Use apps or the full application name.')
            return reply
        guard(app)
        # The original open response may describe the window before activation.
        return current(request,look,app,windows) or blocked(request)
    if name not in ("state","screenshot","act","menu"):return blocked(request)
    previous=windows.get(app) if name=="act" else None
    token=guard(app,previous or "-")
    if not token:
        now=guard(app,"now")
        if previous and now and now!=previous:
            return current(request,look,app,windows,'No step ran. The window changed since it was last read.') or blocked(request)
        # An app can be in front with every window closed. Its menus still work.
        if not now:return blocked(request)
        token=now
    windows[app]=token
    if name!="act":
        reply=(call if name=='screenshot' else look)(request)
        if guard(app,"now")!=token:return blocked(request)
        if name=="state" and not failed(reply) and not args.get('find') and not args.get('menu'):
            windows[app,'titles']=window_titles(state_text(reply))
        return reply
    steps=args.get("steps",[])
    if not steps:return blocked(request)
    if not new and any('selectRow' in step for step in steps):
        if len(steps)!=1 or set(steps[0])!={'selectRow'} or not isinstance(steps[0]['selectRow'],str):
            return selection_error(request)
        read=dict(request,params=dict(name='state',arguments=dict(app=app)))
        fresh=call(read)
        if 'error' in fresh or fresh['result'].get('isError'):return fresh
        cell=row_cells(state_text(fresh)).get(steps[0]['selectRow'])
        if not cell:return selection_error(request)
        if guard(app,'now')!=token:
            return current(request,call,app,windows,'No step ran. The window changed.') or blocked(request)
        reply=call(dict(request,params=dict(params,arguments=dict(app=app,steps=[dict(click=cell)]))))
        if failed(reply):return reply
        return current(request,call,app,windows) or blocked(request,1)
    total=len(steps);strokes=0;i=0;menu=[];notes=[];pictures=[]
    # Drawing along a path is the first engine's. From one spot to another is an ordinary drag.
    path=lambda step:isinstance(step.get('drag'),list) and any(isinstance(p,list) for p in step['drag'])
    while i<total:
        if i and guard(app,'now')!=token:
            return current(request,look,app,windows,f'{i} of {total} steps ran, then the window changed. '
                           'The rest did not run. Continue from this state.') or blocked(request,i)
        if i and held():
            return current(request,look,app,windows,f'{i} of {total} steps ran, then the user started speaking. '
                           'The rest did not run yet.') or blocked(request,i)
        if new and not path(steps[i]):
            # Everything up to the next stroke, or up to a step that may close this window, in one go.
            j=i+1
            while j<total and not path(steps[j]) and not cu3.closes(steps[j-1]):j+=1
            did=new.act(app,steps[i:j],(request['params'].get('_meta') or {}).get('flick',{}).get('yes') if total==1 else None)
            notes.append(did['notes']);menu=did['menu'];pictures=did['pictures']
            if did['kind']!='done':
                reply=current(request,look,app,windows,cu3.tell(did,total,i)) or blocked(request,i+did['ran'])
                if did['kind']=='unsure':reply['result']['isError']=True
                if did['held']:reply['result']['_meta']=dict(flick=dict(held=did['held']))
                return reply
            i=j;continue
        step=steps[i]
        reply=call(dict(request,params=dict(name=name,arguments=dict(args,steps=[step]))))
        if failed(reply):
            reason=state_text(reply)
            if not UNRESOLVED.search(reason.partition('\n')[0]):return reply
            return current(request,look,app,windows,f'{i} of {total} steps ran. Step {i+1} could not run: '
                           +reason.partition('\n')[0][:200]+'. It had no effect.') or reply
        # Canvas contents are never in the read, so pass on what the engine measured.
        drawn=re.search(r'(?m)^# drawn: (.*)$',state_text(reply))
        if drawn and drawn[1].startswith('nothing'):
            return current(request,look,app,windows,f'{i+1} of {total} steps ran, then a drag drew nothing.\n'+drawn[0]) or blocked(request,i+1)
        strokes+=bool(drawn);i+=1
    note='\n'.join(filter(None,notes))
    if strokes:
        note=f'# drawn: the picture changed along {strokes} drag'+'s'*(strokes>1)
        return current(request,look,app,windows,note) or message(request,note)
    # The action delta is not proof. Read the window that is in front now,
    # without a second model turn. Never expose action arguments as evidence.
    reply=current(request,look,app,windows,note,menu) or message(request,
        'All steps ran. Another application is now in front, so the result is unconfirmed. Read the app that '
        'holds the result. Do not repeat the steps.')
    reply['result']['content']+=pictures
    return reply

def preparation_allowed(name,args):
    if name in ('state','apps','open','screenshot'):return True
    steps=args.get('steps')
    return (name=='act' and isinstance(steps,list) and len(steps)==1 and isinstance(steps[0],dict)
            and set(steps[0])=={'selectRow'} and isinstance(steps[0]['selectRow'],str))

BLANK='# part of this window has no elements'
def filled(text,read,patience=.9):
    """A page says what is on it only a moment after it is first asked, so its first read is the frame around it and nothing
    more. Told that much of a window is blank, read once or twice more before anybody has to work from a picture of it."""
    if BLANK not in text or 'WebArea' in text:return text
    size=len(CONTROL_LINES.findall(text));end=time.monotonic()+patience
    while time.monotonic()<end:
        time.sleep(.1);fresh=read()
        if len(CONTROL_LINES.findall(fresh))>size+1:return fresh
    return text
CONTROL_LINES=re.compile(r'(?m)^[ \t]*e\d+ ')
# A page is sent whole. What is cut from its middle can't be acted on, and a long list is where people most want help.
PAGE=40000
def shortened(text,most=PAGE):return text if len(text)<=most else text[:most//2]+'\n[... omitted ...]\n'+text[-(most//2):]

def visible_context(desktop,app,limit=5600,quick=False):
    """Read through the action connection so element IDs share its lifetime."""
    def read():
        nonlocal reply;reply=desktop.rpc('flick/observe',dict(app=app,quickRead=True) if quick else dict(app=app));return reply.get('text','')
    reply={};text=filled(read(),read)
    token=reply.get('token')
    desktop.notice(text)
    if not token or not text.strip() or '(no windows)' in text:return None
    if re.search(r'(?i)securetextfield|passwordfield|password field',text):return None
    text=shortened(text,limit)
    return dict(app=app,token=token,text=text)

# Words that single out one spot. "Do this" or "finish it" is about the activity.
THESE=re.compile(r"(?i)\b(?:this|that|these|those|here|there)\b")
SPOT=re.compile(r"(?i)\b(one|here|there|click|tap|press|hit|select|pick|choose|open|play|drag|drop|move|delete|remove|close|copy|zoom|what|whats|what's|who|which|read|explain|point(?:ing)?|pointer|cursor|mouse)\b")

def pointing(desktop,q):
    """Name what the user is pointing at: selected text, then the control under the pointer."""
    found=[]
    spots=q.get('points') or []
    # “Put this here and that there” is about every place the pointer rested. Otherwise only where it began and ended.
    several=len(THESE.findall(q.get('utterance') or q.get('text') or ''))>1 and len(spots)>2
    for x,y in spots[:6] if several else [spots[0],spots[-1]] if len(spots)>1 else spots:
        text=desktop.rpc('flick/point',dict(x=x,y=y)).get('text','').strip()
        # A spot with nothing readable says something only when the words pick it out.
        if 'no readable control' in text and not SPOT.search(q.get('utterance') or q.get('text') or ''):continue
        if text and text not in found:
            found.append(text)
            for line in text.splitlines():
                control=CONTROL.match(line[9:]) if line.startswith('control: ') else None
                if control:desktop.seen[control[1]]=(control[2],control[3])
    chosen=desktop.rpc('flick/selection',dict(app=q['focus'])).get('text','').strip() if q.get('focus') else ''
    lines=[]
    if chosen:lines.append('Selected text in '+q['focus']+': '+json.dumps(chosen,ensure_ascii=False))
    if several and len(found)>1:
        lines.append('The pointer rested on these while they spoke, in this order, so match them to “this”, “that”, “here” and “there” in the order said: '+' '.join(f'{n}. {json.dumps(t,ensure_ascii=False)}' for n,t in enumerate(found,1)))
        return '\n'.join(lines)
    if found:lines.append('Under the pointer when the request began: '+json.dumps(found[0],ensure_ascii=False))
    if len(found)>1:lines.append('Under the pointer when it ended: '+json.dumps(found[1],ensure_ascii=False))
    return '\n'.join(lines)

def picture(desktop,q,pointed):
    """A window picture for targets with no readable label, such as a canvas or an image."""
    if not pointed or re.search(r'control: e\d+ \w+(?:\[[^\]]*\])? ?(?:=|\\")',pointed) or 'Selected text' in pointed:return None,''
    x,y=q['points'][-1]
    reply=desktop.rpc('flick/shot',dict(app=q['focus'])).get('text','')
    found=re.match(r'(\S+\.png) origin=(-?\d+),(-?\d+) size=(\d+)x(\d+)',reply)
    if not found:return None,''
    path,(left,top,width,height)=found[1],map(int,found.groups()[1:])
    if not (left<=x<left+width and top<=y<top+height):
        os.unlink(path);return None,''
    scale=min(1,1100/width)
    try:subprocess.run(['/usr/bin/sips','-z',str(round(height*scale)),str(round(width*scale)),path],check=True,capture_output=True,timeout=3)
    except (OSError,subprocess.SubprocessError):
        os.unlink(path);return None,''
    return path,(f'The spot has no readable label, so look at the attached picture of the {q["focus"]} window to see what is there. The pointer rests at picture pixel ({round((x-left)*scale)},{round((y-top)*scale)}), which is screen point [{x},{y}]. '
                 f'To act on exactly what is pointed at, use {{"click":[{x},{y}]}}. Click steps take screen points, never picture pixels: '
                 f'another spot (px,py) is [{left}+px/{scale:.3f}, {top}+py/{scale:.3f}].')

def bind_window(flag,view):
    path=flag+'.window'
    with open(path+'.tmp','w') as f:
        json.dump([view['app'],view['token']] if view else None,f)
    os.replace(path+'.tmp',path)

def stale_window(flag,name,args):
    """True when the app read with the request is no longer in front at all."""
    path=flag+'.window'
    if not os.path.exists(path) or name=='apps':return False
    with open(path) as f:bound=json.load(f)
    if not bound or str(args.get('app','')).casefold()!=bound[0].casefold():return False
    return guard(bound[0],'now') is None

def background_target(request,current):
    """Keep the existing task scope even after the person switches apps."""
    names=request.get('targetNames') or []
    if len(names)>1:return None
    app=(names[0] if names else current or request.get('focus') or '').strip()
    if not app or app.casefold() in ('front','frontmost','active'):return None
    allowed=request.get('allowedApps') or [app.casefold()]
    if app.casefold() not in allowed:return None
    return dict(background=True,targetNames=[app],allowedApps=allowed,points=[],canDraw=False,focus='')

def bind_targets(flag,targets):
    path=flag+'.targets'
    with open(path+'.tmp','w') as f:json.dump(targets,f)
    os.replace(path+'.tmp',path)

def allowed_target(flag,name,args):
    if not os.path.exists(flag+'.targets'):return True
    with open(flag+'.targets') as f:allowed=json.load(f)
    if not allowed or name=='apps':return True
    return str(args.get('app','')).strip().casefold() in allowed

def merged(view,text):
    """The screen after a reply. One that only says what changed, as a failed step's does, changes the last read
    rather than replacing it: the question a "Yes" answers may be in either."""
    lines=text.splitlines()
    if any(l.startswith('# window ') for l in lines):return text
    new=[l[2:] for l in lines if re.match(r'^[+~] (?:[et]\d+ |# )',l)]
    bare=lambda l:re.sub(r'^[et]\d+ ','',l)
    gone={bare(l[2:]) for l in lines if l.startswith('- ')}|{bare(l) for l in new}
    named=lambda l:l.split(' ',1)[0] if re.match(r'^[et]\d+ ',l) else None
    told={named(l) for l in new}-{None}
    return '\n'.join([l for l in view.splitlines() if bare(l) not in gone and named(l) not in told]+new) if new or gone else view or text

TURN='Waiting for the screen'
class Screen:
    """The screen belongs to one Flick at a time. Several can think, look things up and work behind other windows
    together, but two of them clicking in front would each find the other's window where its own should be.

    A request keeps the screen until it is finished, or while it waits for the user's answer to a question. The lock is
    the system's own, so a Flick that stops or crashes gives it up. The file says who used the screen last.
    """
    def __init__(self,path=None):
        self.path=path or os.path.join(tempfile.gettempdir(),'flick-screen')
        self.file=None;self.pausing=None;self.guard=threading.RLock()
    def take(self,waiting=lambda:None,pause=.15,cancel=lambda:False):
        """Wait for the screen. True when someone else has used it since this Flick last did."""
        with self.guard:
            if self.pausing:self.pausing.cancel();self.pausing=None
            if not self.file:
                file=open(self.path,'a+');said=0
                while True:
                    if cancel():file.close();return None
                    try:fcntl.flock(file,fcntl.LOCK_EX|fcntl.LOCK_NB);break
                    except OSError:
                        # Saying so again and again is what tells Flick this one is alive.
                        if time.monotonic()-said>8:waiting();said=time.monotonic()
                        time.sleep(pause)
                self.file=file
            self.file.seek(0);last=self.file.read().strip();me=str(os.getpid())
            if last!=me:
                self.file.seek(0);self.file.truncate();self.file.write(me);self.file.flush()
            return last not in ('',me)
    def give(self):
        with self.guard:
            if self.pausing:self.pausing.cancel();self.pausing=None
            if self.file:self.file.close();self.file=None
    def pause(self,after=3):
        """Someone has been asked a question. Most answers are given at once by an earlier Allow."""
        with self.guard:
            if self.file and not self.pausing:
                self.pausing=threading.Timer(after,self.give);self.pausing.daemon=True;self.pausing.start()

def person_in(params):
    """The saved details a step names, put in just before it runs. The model and the record keep only their names."""
    steps=(params.get('arguments') or {}).get('steps')
    if not isinstance(steps,list) or '{me.' not in json.dumps(steps).lower():return params
    import person
    return dict(params,arguments=dict(params['arguments'],steps=[{k:person.real(v) if k in ('type','value') else v for k,v in s.items()} if isinstance(s,dict) else s for s in steps]))
def person_out(result):
    import person
    return person.clean(result)

class Stopped(EOFError,RuntimeError):
    """The process that reads and presses things in apps is gone, or answers no more."""
class Desktop:
    """One guarded MCP connection per bridge, with tools bound at thread start."""
    screen=None;behind=False;written=None;words='';waiting=staticmethod(lambda:None)
    def __init__(self,proxy):
        self.child=subprocess.Popen([sys.executable,*proxy],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
        self.sequence=0
        self.seen={}
        self.view='';self.words='';self.written=Written()
        self.screen=Screen()
        self.moving=lambda:os.path.exists(proxy[2]+'.moving')
        self.replies=queue.Queue()
        def collect():
            try:
                for line in self.child.stdout:self.replies.put(json.loads(line))
            finally:self.replies.put(None)
        threading.Thread(target=collect,daemon=True).start()
        self.rpc('initialize',dict(protocolVersion='2024-11-05',capabilities={},clientInfo=dict(name='Flick',version='1')))
        self.rpc('notifications/initialized',{},notify=True)
        tools=self.rpc('tools/list',{})['tools']
        self.specs=[dict(type='function',name='flick_mac_'+t['name'],description=t['description'],
                         inputSchema=t['inputSchema'],deferLoading=False) for t in tools
                    if t['name'] in ('apps','state','act','open','screenshot','menu')]

    def rpc(self,method,params,notify=False):
        self.sequence+=1
        if method=='tools/call':
            import kit
            # A detail that isn't saved stops this step, not Flick.
            try:params=person_in(params)
            except kit.Refused as no:return dict(isError=True,content=[dict(type='text',text='0 steps ran. '+str(no))])
        msg=dict(jsonrpc='2.0',method=method,params=params)
        if not notify:msg['id']=self.sequence
        try:print(json.dumps(msg),file=self.child.stdin,flush=True)
        except (OSError,ValueError):raise Stopped('Mac controls disconnected') from None
        if notify:return
        deadline=time.monotonic()+{'flick/observe':1.8,'flick/point':1.5,'flick/selection':1,'flick/shot':3,'flick/peek':1,'flick/where':.5,'flick/readrow':3,'tools/call':25}.get(method,6)
        while True:
            try:reply=self.replies.get(timeout=max(0,deadline-time.monotonic()))
            except queue.Empty:
                # Only speculative reads may be abandoned without ending the session.
                # A late reply has a different id and cannot satisfy the next call.
                if method.startswith('flick/'):return {}
                self.child.terminate()
                raise Stopped('Mac controls timed out')
            if reply is None:break
            if reply.get('id')==self.sequence and 'method' not in reply:
                return person_out(reply.get('result',dict(isError=True,content=[dict(type='text',text='Tool failed; check actual state.')])))
        raise Stopped('Mac controls disconnected')

    def notice(self,text):
        """Remember labels by ID so a click can be judged by what it presses."""
        self.view=merged(self.view,text)
        for line in text.splitlines():
            found=CONTROL.match(re.sub(r'^[+~] ','',line))
            if found:self.seen[found[1]]=(found[2],found[3])

    def hold(self,held):
        """The engine stopped before a button these checks had not seen coming. Sent again, that step asks the user."""
        if not held:return
        for key,value in held['step'].items():
            if isinstance(value,str) and key!='value':self.seen['held',key,value]=('Held',held['label'])

    def aim(self,args):
        """Name what each screen point would press, so it is judged like any other click."""
        if self.behind:return
        for step in args.get('steps') or []:
            spot=pressed(step) if isinstance(step,dict) else None
            if not (isinstance(spot,list) and len(spot)==2 and all(isinstance(n,(int,float)) for n in spot)):continue
            self.seen.pop(tuple(spot),None)
            for line in self.rpc('flick/point',dict(x=spot[0],y=spot[1])).get('text','').splitlines():
                found=CONTROL.match(line[9:]) if line.startswith('control: ') else None
                if found:self.seen[tuple(spot)]=(found[2],found[3])

    def invoke(self,name,args,yes=None):
        # Files are read and moved directly: no window, so no turn on the screen.
        if name=='files':
            ok,text=files.run(args['path'],args['do'])
            return dict(success=ok,contentItems=[dict(type='inputText',text=text)])
        # In front, even reading a window brings it forward.
        if self.screen and not self.behind and name!='apps' and args.get('app'):
            changed=self.screen.take(self.waiting,cancel=self.moving)
            if changed is None or self.moving():
                return dict(success=False,contentItems=[dict(type='inputText',text='Switching to background. No step ran. Continue using named controls in the original app.')])
            if changed and name!='open':guard(args['app'])
        if name=='act' and self.written:
            if (words:=self.written.over(args,self.view,self.words)):return dict(success=False,contentItems=[dict(type='inputText',text=keep(words))])
            self.written.note([s for s in args.get('steps') or [] if isinstance(s,dict)])
        for key in [k for k in self.seen if name=='act' and isinstance(k,tuple) and k[0]=='held']:del self.seen[key]
        reply=self.rpc('tools/call',dict(name=name,arguments=args,**(dict(_meta=dict(flick=dict(yes=yes))) if yes else {})))
        self.hold((reply.get('_meta') or {}).get('flick',{}).get('held'))
        self.notice('\n'.join(i['text'] for i in reply.get('content',[]) if i['type']=='text'))
        items=[]
        for item in reply.get('content',[]):
            if item['type']=='text':items.append(dict(type='inputText',text=item['text']))
            if item['type']=='image':items.append(dict(type='inputImage',imageUrl='data:'+item['mimeType']+';base64,'+item['data']))
        return dict(success=not reply.get('isError'),contentItems=items)

def observe(req,call,flag):
    app=req['params']['app']
    if not allowed_target(flag,'state',dict(app=app)):return {}
    token=guard(app,'observe')
    if not token:return {}
    args=dict(app=app)
    if req['params'].get('quickRead'):args['quickRead']=True
    read=dict(req,method='tools/call',params=dict(name='state',arguments=args))
    reply=call(read)
    if 'error' in reply or reply['result'].get('isError') or guard(app,token)!=token:return {}
    return dict(token=token,text=state_text(annotate(reply)))

# Words that are already there change only when the person asked for that. "Write a list" is not that: what is in the
# document stays, whoever put it there. The same rule as `safety::rewrites` on Windows.
REWRITES=re.compile(r"(?i)\b(?:replac|rewrit|rephras|reword|edit|chang|fix|correct|updat|clear|eras|empt|overwrit|delet|remov|translat|proofread|tid(?:y|ied)|clean|format|reformat|improv|polish|convert|sort|shorten|expand|undo|swap|capitali[sz]|fill|blank|wip|reset)\w*\b"
    r"|\b(?:rid|start (?:over|again)|take (?:\w+ ){0,4}(?:out|off|away)|instead|shorter|longer|simpler|(?:turn|make|put) (?:it|this|that|these|those|the)\b)")
AREA=re.compile(r'^(?:[+~] )?(?:# focus: )?(e\d+) TextArea(?: "([^"]*)")? = "(.*?)"(?: \*focused| \(|$)')
HINT=re.compile(r'(?i)(?:message|type|write|ask|search|reply|send|say|add|enter|start)\b.{0,40}$')
def letters(text):return re.sub(r'[\s⏎…]+','',text)
class Written:
    """What Flick itself put into documents, which it may write over."""
    def __init__(self):self.texts=[];self.all=False
    def note(self,steps):
        for s in steps:
            for k in ('type','value'):
                if isinstance(s.get(k),str) and (k=='type' or 'set' in s):self.texts=[*self.texts[-11:],letters(s[k])]
    def theirs(self,text):
        left=letters(text)
        for t in sorted(filter(None,self.texts),key=len,reverse=True):
            # A long text is shown cut short.
            left='' if left and t.startswith(left) else left.replace(t,'')
        return left
    def over(self,args,view,words):
        """What the person wrote that these steps would replace, or None. Works on what the last read showed."""
        steps=[s for s in args.get('steps') or [] if isinstance(s,dict)]
        if not words or REWRITES.search(words):return None
        areas=[(m[1],m[2] or '',m[3],'*focused' in l or '# focus' in l) for l in view.splitlines() if (m:=AREA.match(l))]
        chosen,self.all=self.all,False
        for s in steps:
            hit=None
            if isinstance(s.get('set'),str) and isinstance(s.get('value'),str):
                hit=next((a for a in areas if s['set'] in (a[0],a[1])),None)
                # Everything that was there and more is an addition.
                if hit and letters(s['value']).startswith(letters(hit[2])):hit=None
            elif chosen and ('type' in s and 'into' not in s or str(s.get('key','')).lower() in ('delete','backspace','cmd+x','cmd+v')):hit=next((a for a in areas if a[3]),None)
            chosen=str(s.get('key','')).lower()=='cmd+a'
            # A message box can give its hint as if it were text.
            if hit and not (letters(hit[2]).casefold() in letters(hit[1]).casefold() or HINT.match(hit[2])) and self.theirs(hit[2]):return hit[2][:60]
        self.all=chosen
        return None
def keep(words):
    return (f'No step ran. This document already has words the person did not ask to change ("{words}"), so nothing was written over them. '
        'For something new press cmd+n and write there. To add to this one press cmd+down first, then type.')

UNREAD='unread'
def needs_agreement(args,seen,view,flag):
    """The step to hold back on a route that cannot show Flick's own prompt."""
    with open(flag+'.confirm') as f:words=f.read()
    if any(isinstance(s,dict) and 'drag' in s for s in args.get('steps') or []):return 'A foreground drag'
    if any(isinstance(s,dict) and isinstance(pressed(s),list) for s in args.get('steps') or []):return 'A click on a bare screen point'
    for step in args.get('steps') or []:
        # An ID this guard has not read itself could be any control.
        if isinstance(step,dict) and any(isinstance(step.get(k),str) and re.match(r'e\d+$',step[k]) and step[k] not in seen for k in (*PRESSES,'set','selectRow')):return UNREAD
    return consequence(args,seen,view,words)

def own_tool(req,flag):
    """One of Flick's own tools. The bridge runs it and asks the person where that is needed; this waits for the answer."""
    for old in ('.used','.use'):
        if os.path.exists(flag+old):os.unlink(flag+old)
    with open(flag+'.use.part','w') as f:json.dump(req['params'].get('arguments') or {},f)
    os.replace(flag+'.use.part',flag+'.use')
    end=time.monotonic()+900
    while time.monotonic()<end:
        try:
            with open(flag+'.used') as f:got=json.load(f)
        except FileNotFoundError:time.sleep(.05);continue
        os.unlink(flag+'.used')
        return dict(jsonrpc='2.0',id=req['id'],result=dict(isError=not got['ok'],content=[dict(type='text',text=got['text'])]))
    return message(req,'That took too long, so Flick stopped waiting.')

def main():
    child=subprocess.Popen([sys.argv[1],"mcp"],stdin=subprocess.PIPE,stdout=subprocess.PIPE,text=True)
    def output(msg):print(json.dumps(person_out(msg)),flush=True)
    def call(msg):
        print(json.dumps(msg),file=child.stdin,flush=True)
        if "id" not in msg:return
        for line in child.stdout:
            reply=json.loads(line)
            if reply.get("id")==msg["id"] and "method" not in reply:return reply
            output(reply)
        raise EOFError()
    windows={};seen={};view='';written=Written()
    engine=cu3.Engine(os.path.join(os.path.dirname(os.path.realpath(__file__)),'cu3'),
                      lambda:subprocess.run([sys.argv[1],'trusted'],timeout=4).returncode==0) if cu3.wanted() else None
    holding=lambda:os.path.exists(flag+'.hold') or os.path.exists(flag+'.moving')
    def ready():
        try:return bool(engine and engine.ready())
        except (OSError,subprocess.SubprocessError):return False
    def alone(result):
        if os.path.isfile(flag+'.confirm'):
            # This route has no prompt of Flick's own to show.
            for item in result['result'].get('content',[]):
                if item.get('type')=='text':item['text']=item['text'].replace(cu3.ALONE,'Stop here and ask them, naming exactly what it affects.')
        return result
    def work_behind(req):
        """Background work on cu-core 3, or None when it can't be used here."""
        if req['params']['name']=='screenshot' or not ready():return None
        return alone(cu3.behind(req,engine,windows,window_titles,window_change,STOP,holding,((req['params'].get('_meta') or {}).get('flick') or {}).get('yes')))
    class New:
        """cu-core 3 in front of the user: what dispatch reads and acts with."""
        def look(self,req):return cu3.behind(req,engine,{},window_titles,window_change,STOP,front=True)
        def act(self,app,steps,yes):return cu3.perform(engine,app,steps,STOP,holding,yes,front=True)
    def new():return New() if cu3.everywhere() and ready() else None
    if engine:threading.Thread(target=ready,daemon=True).start()
    try:
        for line in sys.stdin:
            req=json.loads(line)
            flag=sys.argv[2]
            if req.get('method') in ('flick/point','flick/selection','flick/shot','flick/where','flick/readrow'):
                asked=req['method'][6:]
                if asked in ('point','where','readrow') and new():
                    output(dict(jsonrpc='2.0',id=req['id'],result=dict(text=cu3.ask_flick(engine,asked,req['params']))));continue
                reply=call(dict(req,method='tools/call',params=dict(name=asked,arguments=req['params'])))
                output(dict(jsonrpc='2.0',id=req['id'],result={} if failed(reply) else dict(text=state_text(reply))))
                continue
            if req.get('method')=='flick/peek':
                # Read a running app without bringing it forward or opening it.
                app=req['params']['app'];value={}
                running=state_text(call(dict(req,method='tools/call',params=dict(name='apps',arguments={}))))
                if allowed_target(flag,'state',dict(app=app)) and any(line.partition(' [')[0].casefold()==app.casefold() for line in running.splitlines()):
                    read=dict(req,method='tools/call',params=dict(name='state',arguments=dict(app=app)))
                    # The first look has to come from the engine that will act on it: the IDs are its own.
                    reply=(work_behind(read) if os.path.isfile(flag) else None) or (new().look if new() else call)(read)
                    if not failed(reply):value=dict(text=state_text(annotate(reply)))
                output(dict(jsonrpc='2.0',id=req['id'],result=value))
                continue
            if req.get('method') in ('flick/reset','flick/observe'):
                if req['method']=='flick/reset':
                    windows.clear()
                    value={}
                else:
                    value=observe(req,new().look if new() else call,flag)
                    if value:windows[req['params']['app'],'titles']=window_titles(value['text'])
                output(dict(jsonrpc='2.0',id=req['id'],result=value))
                continue
            name=req.get("params",{}).get("name") if req.get("method")=="tools/call" else None
            if name=='flick_use':
                output(own_tool(req,flag));continue
            refused=bool(name and not allowed_target(flag,name,req['params'].get('arguments',{})))
            if name and os.path.exists(flag+'.moving'):
                output(message(req,'Switching to background. No step ran. Use controls in the original app.'));continue
            if name and os.path.exists(flag+'.checking'):
                output(blocked(req));continue
            if refused:
                result=dict(jsonrpc='2.0',id=req['id'],result=dict(isError=True,content=[
                    dict(type='text',text='No action performed. Wrong application for this request. Use the explicitly named app or ask for the missing objective.')]))
            elif name and stale_window(flag,name,req['params'].get('arguments',{})):
                result=blocked(req)
            elif name and os.path.isfile(flag+".review") and name not in ("state","screenshot","apps","menu"):
                result=blocked(req)
            elif name and os.path.isfile(flag+".review"):
                # Read-only inspection must not activate or unminimize another window.
                result=(new().look if name!='screenshot' and new() else call)(req)
            elif name=='act' and os.path.isfile(flag+'.confirm') and (held_back:=needs_agreement(req['params'].get('arguments',{}),seen,view,flag)):
                result=dict(jsonrpc='2.0',id=req['id'],result=dict(isError=True,content=[dict(type='text',text=
                    'No step ran. Read the app with state first and use the IDs it returns. IDs from anywhere else are not valid here.' if held_back==UNREAD else
                    f'No step ran. "{held_back}" needs the user to agree first. Stop here and ask them, naming exactly what it affects.')]))
            elif name=='act' and os.path.isfile(flag+'.confirm') and (words:=written.over(req['params'].get('arguments',{}),view,open(flag+'.confirm').read())):
                result=dict(jsonrpc='2.0',id=req['id'],result=dict(isError=True,content=[dict(type='text',text=keep(words))]))
            elif name and os.path.isfile(flag+".prepare") and not preparation_allowed(name,req["params"].get("arguments",{})):
                result=selection_error(req)
            elif name and name not in ("open","state","screenshot","apps","act","menu"):
                result=blocked(req)
            else:
                if name=='act' and os.path.exists(flag+'.window'):
                    with open(flag+'.window') as f:bound=json.load(f)
                    target=req['params']['arguments'].get('app','')
                    if bound and target.casefold()==bound[0].casefold():windows[target]=bound[1]
                behind_now=os.path.isfile(flag);result=work_behind(req) if name and behind_now else None
                # Codex asks for the tools once, before there is any work. Everything else is somebody else's protocol.
                if not result:result=alone(dispatch(req,call,behind_now,windows,holding,new() if name or req.get('method')=='tools/list' else None)) if name else dispatch(req,call,behind_now,windows,holding,new() if req.get('method')=='tools/list' else None)
                if name and name!='apps' and not failed(result):
                    bind_window(flag,None)
                    if name=='act':written.note([s for s in req['params'].get('arguments',{}).get('steps') or [] if isinstance(s,dict)])
            if name:
                annotate(result)
                if not failed(result):
                    view=state_text(result) or view
                    for shown in view.splitlines():
                        control=CONTROL.match(shown)
                        if control:seen[control[1]]=(control[2],control[3])
            if name and not refused:
                body=result.get("result",{})
                # The audit belongs to this turn. Never persist screenshots or action arguments.
                snippets=[v.get("text","") for v in body.get("content",[]) if v.get("type")=="text"]
                unread=any(v.startswith(('All steps ran. Another','Nothing opened.')) for v in snippets)
                observed=not unread and (name in ("state","apps","open","menu") or
                          name=="act") and not body.get("isError") and 'error' not in result
                entry=dict(tool=name,failed=bool(body.get('isError') or 'error' in result),observation=bool(observed and snippets),
                           text=observation("\n".join(snippets)) if observed else "")
                with open(flag+".trace","a") as trace:print(json.dumps(entry),file=trace)
            if result is not None:
                if req.get('method')=='tools/list' and os.path.exists(flag+'.kit'):
                    with open(flag+'.kit') as f:result.get('result',{}).setdefault('tools',[]).append(json.load(f))
                output(result)
    finally:
        if engine:engine.close()
        child.terminate()


if __name__=="__main__":main()
