# Flick's Windows engine (A) against cu-core's cu.exe (B)

The findings are in `REPORT.md`. This is how to run it all again, on an Apple silicon Mac with the Flick Windows test lab.

## Once: a private copy of the test PC

```sh
export TE_LAB="/Volumes/1tb Drive SSD/test-engines-lab"          # the default
mkdir -p "$TE_LAB/vm" "$TE_LAB/share" "$TE_LAB/out"
cp -c "/Volumes/1tb Drive SSD/Windows Test Lab/vm/"{disk.qcow2,vars.fd} "$TE_LAB/vm/"   # APFS clone; the original is only read
git clone https://github.com/SrihariPHS/cu-core "$TE_LAB/cu-core"
cd test-engines
python3 tepc.py start && (nohup python3 tepc.py serve > "$TE_LAB/serve.log" 2>&1 &)
# after EVERY start, once the desktop is up (the errand runner is started by hand in this copy):
cp boot.ps1 "$TE_LAB/share/" && python3 tepc.py key meta_l+r && sleep 1 &&
  python3 tepc.py text 'powershell -w hidden -c "irm http://10.0.2.100/boot.ps1|iex"' && python3 tepc.py key ret
```

The copy has no network except this Mac's errand server, so it cannot take the other lab's errands or send anything out.

## Every time: a newer cu.exe

```sh
git -C "$TE_LAB/cu-core" fetch && git -C "$TE_LAB/cu-core" checkout <commit>
./build.sh cu                     # ./build.sh builds Flick's shim too
python3 te.py push
python3 te.py go L1 run.py 10 && python3 te.py wait L1 3600          # layer 1, about 1 hour
./run-layer2.sh 10 && python3 te.py wait L2 3600                     # or instead: every layer 2 scenario, about 75 min
python3 te.py pull L1; python3 te.py pull L2
python3 report.py "$TE_LAB/out/L1"; python3 report2.py "$TE_LAB/out/L2"
```

One job only: `python3 te.py go x run.py 3 "3 web form"`. Job names are the keys of `JOBS` in `guest/jobs.py`.
`python3 tepc.py shot file.png` shows the test PC's screen; `python3 tepc.py kill` turns it off.

## What is where

| File | What it is |
|---|---|
| `guest/jobs.py` | the fixed steps of every job, and how each is judged |
| `guest/lib.py` | the two engines behind one face, Windows' own answers for judging, the reset between runs |
| `guest/web.py` | the local test pages; what they receive is the truth |
| `guest/layer2.py`, `guest/userwin.py` | behind the person's window, and several at once |
| `Windows/src/engine_stdio.rs` | test-only: Flick's `Desk` over stdin, compiled only by `cargo test` |
| `tepc.py`, `te.py`, `build.sh` | the private VM, getting files and scripts into it, cross-building both |
