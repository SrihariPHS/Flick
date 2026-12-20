"""Device-local Parakeet v3. Keep the recognizer warm between calls."""
import asyncio,hashlib,os,tempfile,threading,urllib.request
from pathlib import Path

ROOT=Path(os.getenv('LOCALAPPDATA',Path.home()))/'Flick'/'Voice'/'flick-parakeet-v3-2b137cc'
URL='https://huggingface.co/istupakov/parakeet-tdt-0.6b-v3-onnx/resolve/2b137ccbd5ba5421c1e1391a227af0ab94a9beb5/'
FILES={
    'config.json':(221,'eaab520009b972fb278a2ecdadb80661031aac7d14cda8b23b6a89eefe1ddd1c'),
    'vocab.txt':(93939,'d58544679ea4bc6ac563d1f545eb7d474bd6cfa467f0a6e2c1dc1c7d37e3c35d'),
    'decoder_joint-model.int8.onnx':(23543873,'d72f8bc415771d70a03ce0bc5cb4d585ea1affb38d6c8177b44552915e5863b6'),
    'encoder-model.int8.onnx':(636386400,'e8d4ad9e39f32d3fa75d7b688bd125fb9e4e471f84ef633254d8407982c80642')}
_lock=threading.Lock()
_model=None

def installed():
    return all((ROOT/k).is_file() and (ROOT/k).stat().st_size==size for k,(size,_) in FILES.items())

def install(progress):
    ROOT.mkdir(parents=True,exist_ok=True)
    total=sum(n for n,_ in FILES.values())
    done=0
    for name,(size,digest) in FILES.items():
        target=ROOT/name
        if target.exists() and target.stat().st_size==size:
            with target.open('rb') as source:
                if hashlib.file_digest(source,'sha256').hexdigest()==digest:
                    done+=size;continue
        with tempfile.TemporaryDirectory(dir=ROOT) as tmp:
            path=Path(tmp)/name
            sha=hashlib.sha256()
            with urllib.request.urlopen(URL+name,timeout=35) as src,path.open('wb') as f:
                while chunk:=src.read(1024*512):
                    if f.tell()+len(chunk)>size:raise IOError('Unexpected model size')
                    f.write(chunk);sha.update(chunk);progress((done+f.tell())/total)
            if path.stat().st_size!=size or sha.hexdigest()!=digest:raise IOError('Incomplete voice download. Try again.')
            path.replace(target);done+=size

def preload():
    global _model
    with _lock:
        if _model is None:
            import onnx_asr,onnxruntime
            opts=onnxruntime.SessionOptions()
            opts.intra_op_num_threads=min(4,os.cpu_count() or 2)
            _model=onnx_asr.load_model('nemo-conformer-tdt',str(ROOT),quantization='int8',sess_options=opts,providers=['CPUExecutionProvider'])
        return _model

class LocalTranscription:
    async def transcribe(self,pcm,rate):
        import numpy as np
        wave=np.frombuffer(pcm,dtype=np.int16).astype('float32')/32768
        return await asyncio.to_thread(preload().recognize,wave,sample_rate=rate)
