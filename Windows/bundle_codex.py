"""Package the pinned upstream Windows CLI, without optional voice assets."""
import base64,hashlib,shutil,tarfile,urllib.request
from pathlib import Path

URL='https://registry.npmjs.org/@openai/codex/-/codex-0.177.4-win32-x64.tgz'
DIGEST='DYswDG//5F6E1/a5g16ymZV5lx5/zdhiY0tIMGqj2mYOD2/LO3/ymubqjP/HFdMfYv3Lx30mYrz8Fx/YscL+dg=='
FILES=('bin/codex.exe','bin/codex-code-mode-host.exe','codex-resources/codex-command-runner.exe',
       'codex-resources/codex-windows-sandbox-setup.exe','codex-path/rg.exe','codex-package.json')
def bundle_cli(dist,runtime):
    archive=dist/'codex-win.tgz'
    if not archive.exists():urllib.request.urlretrieve(URL,archive)
    with archive.open('rb') as f:
        if hashlib.file_digest(f,'sha512').digest()!=base64.b64decode(DIGEST):
            raise RuntimeError('Codex package integrity check failed')
    root=runtime/'codex'
    with tarfile.open(archive) as tar:
        for item in FILES:
            entry=tar.getmember('package/vendor/x86_64-pc-windows-msvc/'+item)
            if not entry.isfile():raise RuntimeError(item)
            output=root/item
            output.parent.mkdir(parents=True,exist_ok=True)
            with tar.extractfile(entry) as data,output.open('wb') as f:shutil.copyfileobj(data,f)
    for name in ('Codex-LICENSE.txt','Codex-NOTICE.txt'):
        shutil.copy(Path(__file__).with_name(name),root/name)
