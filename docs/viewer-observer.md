# When the last viewer leaves

The observer asks whether any Rex app is still attached to the session. It cannot tell whether an app is visible or presenting frames. It only logs decisions. No renderer receives a command.

## What we checked on 23 December 2026

- We replayed [55 samples from a Windows Hubble flight](https://github.com/kevinswiber/hubble.rex/blob/13051ca/docs/data/viewer-cycle.csv) through the Lua observer with two simulated saver blocks in one session. The 2 → 1 → 2 sequence produced no pause. The 2 → 1 → 0 → 1 → 2 sequence produced one pause and one resume, including the interval where an old lost Windows connection and its replacement coexisted.
- On a private Mac Rex server we supplied a fixed idle command and selected one test session directly so an idle launch could happen without an app. The watcher opened a real terminal layer running sleep. It logged zero apps, logged one proposed pause ten seconds later and left the same block running.
- With the Mac and Windows apps connected to the Windows VM, we ran the observer from the Mac against the Windows session. Closing the Windows window left its app connected this time. Opening another viewer and reconnecting the Mac gave 2 → 1 → 2 → 3. Guest client snapshots confirmed the counts. The observer correctly proposed no pause. A window close is an unreliable way to simulate a disconnect.

## Last viewer disconnect and return

In a 45-second follow-up we used the same two simulated blocks and real app connections. We disconnected the Mac, exited both verified Windows viewers, opened one Windows viewer and reconnected the Mac. Times below are relative to the first observer count received on the Mac.

| Elapsed | Connected apps | Observer output |
| ---: | ---: | --- |
| 0.000 s | 3 | Mac and two Windows viewers |
| 1.790 s | 2 | Mac disconnected |
| 5.089 s | 0 | Both Windows connections lost |
| 15.091 s | 0 | Would pause once |
| 22.788 s | 1 | Windows connected, would resume 1 ms later |
| 29.489 s | 2 | Mac reconnected |

The guest saw both old records marked `lost` in 26 consecutive samples. They were still present when the replacement connected. The observer ignored both stale records and reported one decision per session across the two blocks. The 10.002-second interval measures log receipt. This test did not pause a renderer or measure playback or CPU savings. The original session ended the test with one connected Windows viewer and one connected Mac viewer.

To check a session without launching a saver, run this from the checkout. The helper registers two simulated blocks in memory and listens to real app events. It never opens layers or takes ownership.

```fish
rex --autostart=false do -s SESSION_ID tests/helpers/viewers.lua --for 45s
```

## One scene across panes

Keep a single full-window layer for an uninterrupted scene when all panes wake together. This already gives one renderer, one stream and one dismissal. Starting the same executable in every pane creates independent clocks and uploads even with identical seeds.

If pane borders or independent dismissal matter, try one scene per window with separate crops for visible panes. The renderer needs window coordinates, a shared clock and a resize policy. Measure total encoded bytes and Rex CPU alongside renderer CPU. Crops can save painting work while still requiring one upload per pane. Recheck focus and dismissal when the first pane closes. Keep the viewer decision per session, and remove each tracked block independently.

Before enabling real pauses, check the exact live layer at the deadline, keep the last image visible, accept dismissal during a pause and restart the camera clock without replaying elapsed frames. A connected app hidden in the tray remains outside this policy.

## Cooperative pause

The opt-in `pause_unseen` path was tested on 23 December 2026 with a candidate Hubble HD release build. We ran private Rex servers on the Mac and Windows ARM64 VM with a fixed idle provider and simulated client membership. Both launched the real command through the watcher and kept the same block through a ten-second grace period, pause, resume and key dismissal. The earlier real viewer cycle exercised the observer only.

| Five-second samples | Active Hubble + Rex server | Paused | Resumed |
| --- | ---: | ---: | ---: |
| Mac | 19.18% | 0.00% | 35.99% |
| Windows VM | 14.96% | 0.00% | 25.92% |

Figures are shares of one core. Paused CPU fell below the resolution of the process counters. The watcher also measured 0.00% in each sample. The scene changed over time. These results establish idle savings for a command that honors the request. They do not establish zero energy use, actual viewer latency or savings for arbitrary terminal programs.

## Default for cooperative savers

On 23 December 2026 we retested with the candidate watcher, Hubble adapter and Rust executable in temporary sessions on the live servers. We forced idle for those sessions only and omitted `pause_unseen`. Rust Hubble declared `pause_file = true`. Ordinary commands without that declaration stay outside the pause protocol. Observation mode still suppresses all pause requests.

On Windows the connected count went 2 → 1 → 0 → 1 → 2. The Mac leaving alone did not create a file. When both apps left, Hubble used 0.39% of one core with the file present. After Windows returned the file disappeared and Hubble used 7.28%. On the Mac the watcher requested a pause ten seconds after the only viewer left. Hubble measured 0.00% while paused and 18.20% after the app returned. Each process and block survived until key dismissal. These short checks verify state changes. They do not measure when the client first displayed motion.

## Quick return and resize

The Mac app reconnected after 2.49 seconds, cancelling the ten-second grace timer. We waited past its original deadline with no pause request. On a second disconnect in the same flight we waited for the pause, resized the floating layer and reconnected after 13.14 seconds. The watcher released the signal. The same Hubble process sent 66 uploads at the new pane size of 1566 × 990 pixels, down from 2916 × 1650. Its camera advanced one normal 30 Hz step across the size change and the key closed the saver.

## Rollout

The watcher can ship first. It looks for `pause_file = true` on a command entry. An older plugin without this field keeps its current behavior. The Hubble adapter and executable can ship together afterward. For a rollback set `pause_unseen = false` and let the next idle launch use the new configuration. An existing signal expires even if its watcher stops.
