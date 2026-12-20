"""Local, text-only Flick calls with a 20 ms capture cadence."""
import asyncio,re,threading
from types import SimpleNamespace
import parakeet as local
import numpy as np

def is_stop(words):
    return bool(re.fullmatch(r'(?i)(?:flick[, ]+)?(?:stop|cancel|stop that|never mind)[.! ]*',words.strip()))

def clean_transcript(words):
    return ' '.join(words.split())

def heard_speech(pcm,rate):
    return len(pcm)>=rate*.38

async def microphone():
    import sounddevice as sd
    rate=16000
    try:sd.check_input_settings(channels=1,dtype='int16',samplerate=rate)
    except sd.PortAudioError:rate=int(sd.query_devices(kind='input')['default_samplerate'])
    loop=asyncio.get_running_loop()
    queue=asyncio.Queue(maxsize=100)
    def push(chunk):
        if queue.full():queue.get_nowait()
        queue.put_nowait(chunk)
    def receive(data,frames,when,status):
        loop.call_soon_threadsafe(push,bytes(data))
    with sd.RawInputStream(samplerate=rate,channels=1,dtype='int16',blocksize=rate//50,callback=receive):
        while True:
            frame=await queue.get()
            if rate!=16000:
                samples=np.frombuffer(frame,dtype=np.int16)
                frame=np.interp(np.arange(320)*rate/16000,np.arange(len(samples)),samples).astype(np.int16).tobytes()
            yield frame,16000

class EnergyVAD:
    def __init__(self,hangover_ms):
        self.frames=[];self.floor=65;self.active=False;self.quiet=0;self.delay=hangover_ms//20
    def feed(self,chunk,emit_speech=False):
        level=np.sqrt(np.mean(np.frombuffer(chunk,dtype=np.int16).astype(float)**2))
        self.frames.append(chunk)
        if not self.active:
            self.frames=self.frames[-10:]
            if level<max(180,self.floor*2.7):
                self.floor=.95*self.floor+.05*level
                return []
            self.active=True
            return [SimpleNamespace(kind='start')]
        self.quiet=self.quiet+1 if level<max(130,self.floor*1.8) else 0
        if self.quiet>=self.delay or len(self.frames)>=1250:
            pcm=b''.join(self.frames)
            self.frames=[];self.active=False;self.quiet=0
            return [SimpleNamespace(kind='end',pcm=pcm)]
        return []

class Call:
    def __init__(self,status,text):
        self.status=status
        self.text=text
        self.end=threading.Event()
        self.mute=threading.Event()
        self.epoch=0

    def pause(self,on):
        self.epoch+=1
        if on:self.mute.set()
        else:self.mute.clear()

    def stop(self):
        self.end.set()
        self.pause(True)

    def prepare(self):
        previous=-1
        def report(value):
            nonlocal previous
            if self.end.is_set():raise InterruptedError()
            pct=int(value*100)
            if pct!=previous:self.status(f'Preparing Parakeet · {pct}%');previous=pct
        if not local.installed():local.install(report)
        if self.end.is_set():return
        self.status('Warming up voice recognition…')
        local.preload()

    async def listen(self,source=microphone,recognizer=None):
        stt=recognizer or local.LocalTranscription()
        while not self.end.is_set():
            if self.mute.is_set():
                await asyncio.sleep(.08)
                continue
            epoch=self.epoch
            vad=EnergyVAD(hangover_ms=390)
            stream=source()
            try:
                first=True
                while not self.end.is_set() and epoch==self.epoch:
                    chunk,rate=await asyncio.wait_for(anext(stream),3)
                    if epoch!=self.epoch:break
                    if first:self.status('Listening');first=False
                    for event in vad.feed(chunk,emit_speech=False):
                        if event.kind=='start':self.status('Hearing you…')
                        if event.kind!='end':continue
                        if not heard_speech(event.pcm,rate):
                            self.status('Listening')
                            continue
                        self.status('Transcribing…')
                        words=clean_transcript(await stt.transcribe(event.pcm,rate))
                        if epoch!=self.epoch or self.end.is_set():break
                        if words:self.text(words,epoch)
                        self.status('Listening' if words else 'No words heard · listening')
            finally:await stream.aclose()

    def run(self):
        self.prepare()
        for attempt in range(3):
            try:return asyncio.run(self.listen())
            except Exception:
                if self.end.is_set():return
                if attempt==2:raise
                self.status('Reconnecting microphone…')
                if self.end.wait(.5):return
