#!/usr/bin/env python3
"""Claude's account commands, entirely in the setup test's temporary directory."""
import json, pathlib, sys, time

base = pathlib.Path(sys.argv[0])
mode = base.with_suffix('.how').read_text().strip()
signed = base.with_suffix('.signed')
if mode == 'old':
    sys.exit(2)
if sys.argv[1:] == ['auth', 'status', '--json']:
    ok = signed.exists()
    print(json.dumps({'loggedIn': ok}))
    sys.exit(0 if ok else 1)
if sys.argv[1:] != ['auth', 'login']:
    sys.exit(3)
if mode == 'offline':
    sys.exit(1)
if mode == 'link-first':
    print('Sign in at:\nhttps://claude.com/cai/oauth/authorize?state=example', flush=True)
    time.sleep(.08)
    print('Opening your browser… If it doesn’t open, copy the link above.', flush=True)
    time.sleep(30)
elif mode == 'did-not-open':
    print('If your browser did not open, go to: https://claude.ai/oauth/authorize?state=example', flush=True)
    time.sleep(30)
elif mode == 'link-only':
    print('https://platform.claude.com/oauth/authorize?state=example', flush=True)
    time.sleep(30)
else:
    print('If the browser didn’t open, visit:', file=sys.stderr)
    print('https://claude.ai/oauth/authorize?state=example', file=sys.stderr, flush=True)
if mode == 'code':
    print('Paste code here if prompted > ', end='', flush=True)
    if sys.stdin.readline().strip() != 'example':
        sys.exit(1)
elif mode == 'never':
    time.sleep(60)
elif mode == 'unconfirmed':
    sys.exit(0)
signed.touch()
