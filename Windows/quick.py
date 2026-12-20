"""Only use exact, non-destructive shortcuts in a recognized browser."""
import re
BROWSERS={'chrome.exe','msedge.exe','brave.exe','firefox.exe','vivaldi.exe','opera.exe'}
def shortcut(words,exe):
    if exe.lower() not in BROWSERS:return None
    phrase=re.sub(r'[.!?]+$','',words.strip().casefold())
    return {'next tab':'ctrl+tab','previous tab':'ctrl+shift+tab','new tab':'ctrl+t',
            'zoom in':'ctrl+=','zoom out':'ctrl+-','reset zoom':'ctrl+0'}.get(phrase)
