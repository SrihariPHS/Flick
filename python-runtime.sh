#!/bin/zsh
# The Python that Flick’s own abilities run on. A new Mac has none: its /usr/bin/python3 only offers to install Apple's developer
# tools. This unpacks the parts Flick uses from a pinned standalone build.
set -eu
cd "${0:A:h}"
stamp=3.13.18-20261215-1
[[ -f runtime/build/python/stamp && $(<runtime/build/python/stamp) == $stamp ]] && exit 0
mkdir -p runtime/build/python
packed=runtime/build/python/python.tar.gz
sum=d48c41b0e03bb060c3a87e18b00e4b1947671fb0286fa6c9066e1637f40c82c8
if ! echo "$sum  $packed" | shasum -a 256 -c - >/dev/null 2>&1; then
  curl --retry 3 -fsSL "https://github.com/astral-sh/python-build-standalone/releases/download/20261215/cpython-3.13.18%2B20261215-aarch64-apple-darwin-install_only_stripped.tar.gz" -o "$packed"
  echo "$sum  $packed" | shasum -a 256 -c -
fi
skip=()
for part in test idlelib tkinter turtledemo ensurepip site-packages pydoc_data sqlite3 dbm curses config-3.13-darwin venv wsgiref xmlrpc unittest _pyrepl __phello__; do skip+=(--exclude "python/lib/python3.13/$part"); done
for part in turtle.py pydoc.py doctest.py pdb.py mailbox.py; do skip+=(--exclude "python/lib/python3.13/$part"); done
for part in _tkinter _sqlite3 _dbm _curses readline _xxtestfuzz xxsubtype _test _codecs_ _multibytecodec _lsprof _interp; do skip+=(--exclude "python/lib/python3.13/lib-dynload/$part*"); done
rm -rf runtime/build/python/python
tar -xzf "$packed" -C runtime/build/python $skip --exclude '__pycache__' python/bin/python3.13 python/lib/python3.13
mv runtime/build/python/python/bin/python3.13 runtime/build/python/python/bin/python3
# Compiled now and never again, so nothing is written inside the signed app.
python=runtime/build/python/python/bin/python3
$python -m compileall -q -j 0 --invalidation-mode unchecked-hash runtime/build/python/python/lib/python3.13
$python -c 'import json,re,subprocess,threading,tempfile,shutil,urllib.parse,dataclasses,unicodedata,signal,queue,itertools,fcntl,base64,collections,hashlib'
echo $stamp >runtime/build/python/stamp
