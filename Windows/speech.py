"""Flick's local Freefall speech session. Microphone opens only on Start."""
import asyncio
import threading
from dataclasses import replace
from freefall.audio import local_speech as local
from freefall.audio.sources import mic_chunks,resample

async def microphone():
    import sounddevice as sd
    rate=16000
    try:
        sd.check_input_settings(channels=1,dtype='int16',samplerate=rate)
    except sd.PortAudioError:
        rate=int(sd.query_devices(kind='input')['default_samplerate'])
    stream=mic_chunks(rate=rate)
    try:
        async for chunk,hz in stream:
            yield resample(chunk,hz,16000),16000
    finally:
        await stream.aclose()

from freefall.audio.utterance import clean_transcript,heard_speech
from freefall.audio.vad import EnergyVAD

SPEC=local.DEFAULT
# Keep the verified Windows download separate from other Freefall installations.
model=local.MODELS[SPEC]
local.MODELS[SPEC]=replace(model,folder='flick-parakeet-v3-2b137cc',revision='2b137ccbd5ba5421c1e1391a227af0ab94a9beb5',
    files={**model.files,
        'config.json':('config.json',221,'eaab520009b972fb278a2ecdadb80661031aac7d14cda8b23b6a89eefe1ddd1c'),
        'decoder_joint-model.int8.onnx':('decoder_joint-model.int8.onnx',23543873,'d72f8bc415771d70a03ce0bc5cb4d585ea1affb38d6c8177b44552915e5863b6'),
        'encoder-model.int8.onnx':('encoder-model.int8.onnx',636386400,'e8d4ad9e39f32d3fa75d7b688bd125fb9e4e471f84ef633254d8407982c80642')})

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
        if not local.installed(SPEC):local.install(SPEC,report)
        if self.end.is_set():return
        self.status('Warming up voice recognition…')
        local.preload(SPEC)

    async def listen(self,source=microphone,recognizer=None):
        stt=recognizer or local.LocalTranscription(SPEC)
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
