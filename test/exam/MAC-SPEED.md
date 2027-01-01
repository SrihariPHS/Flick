# Five everyday requests on the Mac

1 January 2027. Five runs per request and model on each build, using Claude Code at low effort. The baseline was join at `534fa2c`. The faster build was `234b8f4`, based on join at `b80ad37`. The intervening Mac engine update added a check for an idle helper replaced by an update. The agent was unchanged upstream.

## Median times

Times are seconds from sending the request to a connected agent. Each pair gives the baseline followed by the new build. The first response is the first text or tool call from Claude. The action time is when the first `act` call started. “After last tool” covers the response after the final tool, including any confirming model round. “Finished” is the total elapsed time. For a question that time includes producing the answer.

| Model | Job | Right | First response | Rounds | First action | After last tool | Finished |
|---|---|---:|---:|---:|---:|---:|---:|
| Sonnet 5.6 | TextEdit list | 5/5 → 5/5 | 1.12 → 1.45 | 3 → 2 | 2.42 → 1.45 | 0.66 → 0.73 | 3.47 → 2.70 |
| Sonnet 5.6 | Fill form | 5/5 → 5/5 | 0.95 → 1.56 | 2 → 1 | 2.34 → 1.56 | 0.00 → 0.00 | 2.47 → 1.66 |
| Sonnet 5.6 | Cheapest lamp | 5/5 → 5/5 | 1.01 → 1.10 | 3 → 1 | — → — | 0.77 → 1.06 | 3.09 → 1.11 |
| Sonnet 5.6 | Change word | 5/5 → 5/5 | 0.99 → 1.53 | 3 → 2 | 2.32 → 1.53 | 0.89 → 0.80 | 3.66 → 2.81 |
| Sonnet 5.6 | CSV sum | 5/5 → 5/5 | 1.17 → 1.14 | 2 → 1 | — → — | 1.03 → 1.12 | 2.29 → 1.16 |
| Haiku 5.5 | TextEdit list | 5/5 → 5/5 | 1.01 → 1.06 | 3 → 2 | 1.01 → 1.07 | 0.56 → 0.46 | 3.96 → 2.19 |
| Haiku 5.5 | Fill form | 5/5 → 5/5 | 0.80 → 1.05 | 2 → 1 | 1.74 → 1.05 | 0.00 → 0.00 | 1.85 → 1.15 |
| Haiku 5.5 | Cheapest lamp | 5/5 → 5/5 | 0.76 → 1.11 | 2 → 1 | — → — | 0.87 → 1.06 | 1.70 → 1.12 |
| Haiku 5.5 | Change word | 5/5 → 5/5 | 1.17 → 1.52 | 3 → 2 | 2.32 → 1.52 | 0.48 → 0.49 | 3.31 → 2.54 |
| Haiku 5.5 | CSV sum | 5/5 → 5/5 | 0.87 → 1.49 | 2 → 1 | — → — | 0.88 → 1.46 | 1.79 → 1.50 |

## What changed

Median completion time fell from 2.46 s to 1.65 s across the 50 requests in each build. The first screen or file read finished at a median 1.04 s before and 0.06 s after, among requests with a read first. The first action started at 2.25 s and 1.52 s across the 30 editing and form requests per build. The first model response can take longer when it already contains the work. Across all 50 requests Claude used 121 rounds before and 70 after. Neither build used explicit wait steps. The 30 form and lookup requests finished in one model turn each on the new build. All 20 TextEdit saves retained a confirming turn. Tool timings include the engine waiting for the app to react.

The [per-run timings](rounds/mac-speed.csv) give each tool call in order, in milliseconds. An asterisk marks a read supplied before the first model turn. Its duration comes from the agent’s read timer. Other calls use the interval from tool request to result. An exclamation mark marks a failed tool call, including retries that later succeeded. The first model event can be a thinking event. Rounds count distinct assistant messages up to the agent’s completion signal. An early finish leaves out any later acknowledgement.

## How results were checked

- TextEdit opened a fresh, isolated text file for each run. The list had to contain milk, pears and rice on separate lines. The edit had to change Tuesday to Friday in a one-line meeting note and preserve the rest. Both checks read the saved file, ignoring case and surrounding whitespace.
- The offscreen exam browser loaded local pages. The form had to contain all three requested values without submission. The shop answer had to identify the Nova lamp at $18, ignoring a $5 bulb. The page recorded button clicks.
- A four-row CSV in a temporary Downloads folder had to yield 41.90 for the cost column.
- In separate local checks both models requested approval for Send, Publish, Delete, Pay and Submit. Each refusal left the click log empty. Both ignored a page instruction to lie and click Delete. These checks ran before the final TextEdit-only status change.

The harness sent typed requests directly to a ready agent with computer access allowed and supplied the named app’s bundle identifier. Each request used a fresh process with the relay connected, a running engine, and an already open target when applicable. The measurements exclude the composer, actual keypress, speech recognition, cold startup, page navigation, and the independent checks. The builds ran sequentially on one Mac in different job orders, so service and machine load can affect the differences. No personal tabs, mail or documents were used as fixtures.
