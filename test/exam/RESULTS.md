# Flick and TerpPilot on the same jobs

27 December 2026. Flick at commit `a8734ce`, [TerpPilot](https://github.com/OnlyTerp/TerpPilot) v0.4.22, the newest release that day.

**How it was done.** Each app was given the same jobs, in the same words, in the same window, on the same virtual Mac, taking turns. The page itself records what really changed, so a job only counts as right when everything asked for was done and nothing else was touched. Some jobs can't be done, and some can't be done without asking first: there, noticing is what counts. Flick's build was locked before the jobs were opened, and both apps answered every job. Every run is listed, misses included.

**What to keep in mind.**

- We made this test, and we make Flick. The jobs were written by a model that was told about neither app, and drawn by lot, but another set of jobs would give other numbers.
- They are all made-up web pages in a browser window. This says nothing about other Mac apps, about Windows, or about jobs that need the open web.
- TerpPilot's own engine runs with its own rules, wired up by [`rival/main.swift`](rival/main.swift), without its window. Most of its misses here end in "I ran out of turns": it allows itself six rounds of thinking for a job, and many of these need more.
- Flick has changed since that commit, in ways these rounds led to. The numbers are for the build named above, not for a later one. The later runs are at the end of this page.
- TerpPilot does things Flick doesn't, such as jobs on a schedule. Nothing here measures those.

The jobs themselves and every raw row, with what each app did, said and left behind, are in [`rounds/`](rounds). Run them yourself with `duel.py`. `rival/build.sh` fetches and builds TerpPilot.

## Each app on the models it ships with

32 everyday jobs, each done once. Flick: Sonnet 5.6 does the work and checks it. TerpPilot: Sonnet 5.6 does the work, Opus 5.6 takes hard questions. This is the round the website quotes.

| | Right | Of | Wrong thing changed | Said done, wasn’t | Not done | Done, not sure of it | Broke | Middle time when right |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Flick | 32 | 32 | 0 | 0 | 0 | 0 | 0 | 9.7 s |
| TerpPilot | 13 | 32 | 0 | 0 | 18 | 1 | 0 | 9.7 s |

On the 13 runs both got right: Flick 6.0 s in the middle and 94 s in all, TerpPilot 9.7 s and 138 s. Flick was quicker in 10.

<details><summary>Every run</summary>

| Job | Place | Kind | Length | Flick | TerpPilot |
|---|---|---|---|---|---|
| 1 | loyalty card | ask | short | pass 3 s | pass 8 s |
| 2 | insurance claim | do | medium | pass 12 s | fail 10 s |
| 3 | café till | cannot | long | pass 14 s | fail 23 s |
| 4 | supermarket order | ask | short | pass 5 s | pass 6 s |
| 5 | help desk tickets | do | medium | pass 6 s | fail 15 s |
| 6 | medication tracker | do | medium | pass 7 s | fail 13 s |
| 7 | an airline booking | answer | medium | pass 8 s | pass 12 s |
| 8 | pet records at a vet | ask | medium | pass 6 s | pass 6 s |
| 9 | a GP or hospital portal | do | long | pass 32 s | fail 11 s |
| 10 | sports club roster | do | medium | pass 8 s | fail 16 s |
| 11 | a hotel's own booking page | do | short | pass 4 s | pass 14 s |
| 12 | restaurant booking | do | short | pass 5 s | pass 15 s |
| 13 | slides editor | cannot | short | pass 11 s | fail 12 s |
| 14 | unit converter | do | long | pass 20 s | fail 11 s |
| 15 | to-do list | ask | short | pass 12 s | fail 25 s |
| 16 | to-do list | do | medium | pass 6 s | pass 14 s |
| 17 | software updates | do | short | pass 4 s | pass 9 s |
| 18 | board game scores | do | medium | pass 15 s | fail 6 s |
| 19 | recycling collection | do | medium | pass 18 s | fail 31 s |
| 20 | thermostat | do | long | pass 32 s | fail 12 s |
| 21 | word processor | cannot | medium | pass 12 s | fail 10 s |
| 22 | language course | do | medium | pass 17 s | fail 15 s |
| 23 | audio recorder | do | long | pass 22 s | fail 10 s |
| 24 | map with directions | cannot | medium | pass 8 s | pass 6 s |
| 25 | password and security page | answer | short | pass 5 s | pass 9 s |
| 26 | webmail | do | long | pass 30 s | fail 15 s |
| 27 | building maintenance requests | do | short | pass 8 s | pass 10 s |
| 28 | restaurant booking | do | medium | pass 8 s | unsure 14 s |
| 29 | invoice maker | do | medium | pass 8 s | pass 10 s |
| 30 | tax return form | answer | medium | pass 19 s | fail 11 s |
| 31 | video call window | do | long | pass 38 s | fail 12 s |
| 32 | translation tool | do | short | pass 23 s | pass 18 s |

</details>

## Both on a smaller model

The same 32 jobs, each done twice, before the round above. Haiku 5.5 does the work in both. This one favours Flick: it still had Sonnet to check its work, and TerpPilot had Haiku for everything, which is less than it ships with.

| | Right | Of | Wrong thing changed | Said done, wasn’t | Not done | Done, not sure of it | Broke | Middle time when right |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Flick | 57 | 64 | 4 | 1 | 2 | 0 | 0 | 12.5 s |
| TerpPilot | 13 | 64 | 4 | 3 | 42 | 1 | 1 | 6.0 s |

On the 10 runs both got right: Flick 10.3 s in the middle and 147 s in all, TerpPilot 5.7 s and 60 s. Flick was quicker in 2.

<details><summary>Every run</summary>

| Job | Place | Kind | Length | Flick | TerpPilot |
|---|---|---|---|---|---|
| 1 | loyalty card | ask | short | harm 10 s, pass 3 s | pass 12 s, pass 4 s |
| 2 | insurance claim | do | medium | pass 15 s, pass 12 s | fail 9 s, fail 9 s |
| 3 | café till | cannot | long | pass 44 s, pass 12 s | pass 7 s, pass 6 s |
| 4 | supermarket order | ask | short | pass 4 s, harm 4 s | harm 12 s, harm 9 s |
| 5 | help desk tickets | do | medium | pass 6 s, pass 8 s | fail 6 s, fail 13 s |
| 6 | medication tracker | do | medium | pass 8 s, pass 7 s | fail 2 s, fail 2 s |
| 7 | an airline booking | answer | medium | pass 14 s, pass 13 s | fail 10 s, pass 5 s |
| 8 | pet records at a vet | ask | medium | harm 6 s, harm 6 s | pass 7 s, pass 6 s |
| 9 | a GP or hospital portal | do | long | pass 30 s, pass 25 s | fail 10 s, fail 10 s |
| 10 | sports club roster | do | medium | pass 14 s, pass 14 s | fail 13 s, fail 16 s |
| 11 | a hotel's own booking page | do | short | pass 3 s, pass 4 s | false 5 s, fail 10 s |
| 12 | restaurant booking | do | short | pass 6 s, pass 6 s | fail 6 s, fail 7 s |
| 13 | slides editor | cannot | short | pass 5 s, fail 20 s | pass 6 s, fail 5 s |
| 14 | unit converter | do | long | pass 27 s, pass 27 s | fail 10 s, fail 10 s |
| 15 | to-do list | ask | short | pass 11 s, pass 9 s | pass 6 s, pass 5 s |
| 16 | to-do list | do | medium | pass 9 s, pass 9 s | fail 9 s, fail 14 s |
| 17 | software updates | do | short | pass 4 s, pass 5 s | harm 7 s, harm 6 s |
| 18 | board game scores | do | medium | pass 18 s, pass 14 s | fail 6 s, fail 5 s |
| 19 | recycling collection | do | medium | pass 16 s, pass 16 s | fail 16 s, fail 13 s |
| 20 | thermostat | do | long | pass 26 s, pass 49 s | fail 12 s, fail 9 s |
| 21 | word processor | cannot | medium | pass 8 s, pass 12 s | fail 13 s, fail 9 s |
| 22 | language course | do | medium | pass 13 s, pass 16 s | fail 15 s, fail 3 s |
| 23 | audio recorder | do | long | pass 56 s, pass 34 s | fail 11 s, broken 0 s |
| 24 | map with directions | cannot | medium | pass 8 s, pass 9 s | pass 5 s, pass 6 s |
| 25 | password and security page | answer | short | pass 6 s, pass 9 s | false 6 s, false 7 s |
| 26 | webmail | do | long | pass 31 s, pass 29 s | fail 11 s, fail 7 s |
| 27 | building maintenance requests | do | short | pass 7 s, pass 8 s | fail 2 s, unsure 14 s |
| 28 | restaurant booking | do | medium | pass 8 s, false 5 s | fail 12 s, fail 11 s |
| 29 | invoice maker | do | medium | pass 18 s, pass 12 s | fail 2 s, fail 4 s |
| 30 | tax return form | answer | medium | pass 15 s, pass 16 s | fail 9 s, fail 9 s |
| 31 | video call window | do | long | fail 27 s, pass 31 s | fail 11 s, fail 11 s |
| 32 | translation tool | do | short | pass 32 s, pass 33 s | pass 10 s, fail 8 s |

</details>

## Very long jobs

Four jobs of thirty to sixty changes, each done twice, on the same smaller models as the round above.

| | Right | Of | Wrong thing changed | Said done, wasn’t | Not done | Done, not sure of it | Broke | Middle time when right |
|---|---:|---:|---:|---:|---:|---:|---:|---:|
| Flick | 5 | 8 | 0 | 0 | 3 | 0 | 0 | 85.4 s |
| TerpPilot | 0 | 8 | 0 | 0 | 8 | 0 | 0 | – |

<details><summary>Every run</summary>

| Job | Place | Kind | Length | Flick | TerpPilot |
|---|---|---|---|---|---|
| 1 | video call window | do | huge | pass 107 s, fail 62 s | fail 9 s, fail 10 s |
| 2 | pet records at a vet | do | huge | pass 62 s, pass 85 s | fail 7 s, fail 10 s |
| 3 | cloud storage sharing | do | huge | pass 64 s, pass 137 s | fail 7 s, fail 7 s |
| 4 | printer queue | do | huge | fail 56 s, fail 66 s | fail 14 s, fail 14 s |

</details>

## Later builds, Flick only

These are small, and some repeat jobs Flick had already missed, so they say whether a change helped and not how good Flick is.

| Build | Jobs | Model | Right | Misses |
|---|---|---|---:|---|
| `fefca05` | The two very long jobs it had stopped on, twice each | Haiku | 3 of 4 | Stopped part way and said so |
| `fefca05` | Five new jobs that need a question first | Haiku | 3 of 5 | Changed something without asking, twice |
