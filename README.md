# screensaver.rex

A screensaver for [Rex](https://www.superlogical.com/rex/docs). When you stop typing and moving the pointer, a floating pane opens over the window of each session you have open, and a saver plays in it until you are back. Or give [each pane its own](#a-saver-over-each-pane).

https://github.com/user-attachments/assets/e31c6ea2-209a-4aa8-af30-1a1f0435c5b0

It ships with six savers, all on black:

- `dvd`: a bouncing DVD logo, where every glyph is its own pixel of a rainbow that drifts across the logo, jumps to a new color at each wall, and sparkles on a corner hit.
- `fire`: flames along the bottom of the window.
- `life`: Conway's Game of Life. Cells are born bright, deepen in color with age, and leave a fading trail, and a new colony is sown when one settles.
- `matrix`: glyphs that rain down in green columns.
- `pipes`: pipes that grow and turn until they fill the screen, then start over.
- `starfield`: a flight through stars that brighten and speed up as they pass.

Savers are plain Lua files, so you can add your own. Any terminal program can be a saver too, and so can a [block from a Rex plugin](#a-rex-block).

It works across Rex, whatever is running in your panes: a shell, an editor, a coding agent.

## Requirements

- [Rex](https://www.superlogical.com/rex/docs) with floating panes (`session.new_layer`)
- macOS or Windows on the machine you sit at. Its sessions get savers, and so can [sessions on other hosts](#sessions-on-other-hosts), including Linux.
- [clutch.rex](https://github.com/kevinswiber/clutch.rex), or a `require` in your own `init.lua`

Tested on 2026-12-19 with these versions of the Rex server and CLI:

| System | Rex |
| --- | --- |
| macOS | 1.1.0-snapshot.3792 (on 2026-12-24), 1.1.0-preview.2 (on 2026-12-21), 1.1.0-snapshot.3518 and 1.0.2-snapshot.3416 |
| Windows 11 | 1.1.0-snapshot.3518 |
| Ubuntu 26.10, as another host | 1.1.0-snapshot.3507 |

## Installation

Install it on the machine you sit at. That is where Rex's Lua runs and where idle time is measured. Other hosts need nothing installed.

On Windows, read `%APPDATA%\rex` wherever this page says `~/.config/rex`, and see [Windows](#windows) if your Rex server runs as a service.

### With clutch.rex

1. Set up [clutch.rex](https://github.com/kevinswiber/clutch.rex#installation) if you haven't.
2. Add a plugin spec in `~/.config/rex/plugins/screensaver.lua`:

   ```lua
   return {
     {
       "kevinswiber/screensaver.rex",
       opts = {
         idle_minutes = 5,
       },
     },
   }
   ```

3. Reload your Rex config (`rex config reload`) and run **Plugins: Sync** from the command palette, or `rex do clutch_sync reload=true`.

### Without a plugin manager

Clone the repository and call `setup()` from `~/.config/rex/init.lua`:

```lua
local dir = os.getenv("HOME") .. "/src/screensaver.rex" -- on Windows, os.getenv("USERPROFILE")
package.path = dir .. "/lua/?.lua;" .. dir .. "/lua/?/init.lua;" .. package.path

require("screensaver").setup({ idle_minutes = 5 })
```

Then reload your Rex config (`rex config reload`).

## How it works

- **Starting.** After `idle_minutes` without a key, a click, or a pointer move, a saver starts in the active window of every session a Rex app on this machine has open. The [`cover`](#a-saver-over-each-pane) option starts one over each pane there instead.
- **Waking.** Any key, a click, the wheel, or a moved pointer closes it, and the focus goes back to the pane you were in. The [`wake`](#what-wakes-a-saver) option narrows that down. The key that wakes the saver goes to the saver, not to your shell. One saver waking closes the rest, unless [each wakes on its own](#savers-that-wake-on-their-own).
- **Once per absence.** A saver that you close, or that fails, doesn't come back until you have been active and gone idle again.
- **Not over your own.** A window where you already run a saver in a pane of your own is left as it is. That is a command from the [`savers`](#any-terminal-program) option typed at a shell, or a Lua saver under `rex do lua/screensaver/run.lua`. The other sessions still get theirs.

Rex's configuration file gets no events and no timers, so a small watcher runs beside the server: `rex do lua/screensaver/watch.lua --all`. `setup()` starts it each time the config loads, and each load replaces the watcher before it, which is how a changed option takes effect. It stops when the server does. Its log is `watcher.log` in the [`state_dir`](#options).

## Actions

| Action | Palette title | What it does |
| --- | --- | --- |
| `screensaver_start` | **Start Screensaver** | Starts a saver over the focused window, or over each of its panes. Takes an optional `name`. |
| `screensaver_choose` | **Choose Screensaver…** | Lists the savers and starts the one you pick. |
| `screensaver_stop` | **Stop Screensaver** | Closes every saver, in every session. |
| `screensaver_list` | **List Screensavers** | Lists every saver and where it comes from. Choosing one starts it. |
| `screensaver_status` | **Screensaver Status** | Shows the options in use, whether the watcher started, and how many savers are showing. |

The last two show a list in the palette. Run from the CLI, they return their results instead, for scripts.

```sh
rex do screensaver_start
rex do screensaver_start name=pipes
rex do screensaver_list --json
```

## Options

| Option | Default | Description |
| --- | --- | --- |
| `idle_minutes` | `5` | Minutes of idleness before a saver starts. `0` never starts one. |
| `saver` | `"dvd"` | The saver to start: a name, `"random"`, or a list of names to pick from at random. |
| `wake` | `{ "key", "click", "scroll", "move" }` | What closes a saver. See [What wakes a saver](#what-wakes-a-saver). |
| `cover` | `"window"` | What a saver goes over: `"window"` for one over the whole window, or `"panes"` for one over each pane. See [A saver over each pane](#a-saver-over-each-pane). |
| `wake_all` | `true` | Whether waking one saver wakes them all. See [Savers that wake on their own](#savers-that-wake-on-their-own). |
| `bounds` | `{ 0, 0, 1, 1 }` | Where a saver's floating pane sits, as `{ x, y, width, height }` fractions of what it covers. |
| `savers` | `{}` | More savers by name. See [Adding a saver](#adding-a-saver). |
| `dir` | `~/.config/rex/screensavers` | A directory whose `*.lua` files are savers. `false` for none. |
| `sessions` | `"attached"` | Which sessions get a saver on idle: `"attached"` for the ones a Rex app has open, or `"all"`. |
| `observe_viewers` | `false` | [Log viewer changes](#observing-viewers) for savers this watcher starts on idle. |
| `pause_unseen` | `true` | [Request a pause](#pausing-a-command-saver) when the last attached app leaves. |
| `hosts` | `{}` | Other hosts whose sessions get a saver on idle too. See [Sessions on other hosts](#sessions-on-other-hosts). |
| `key` | `false` | A key that starts the saver, such as `"ctrl+cmd+l"`. |
| `idle` | `"auto"` | What measures idle time: `"auto"`, `"mac"`, `"windows"`, `"command"`, or `"none"`. |
| `idle_command` | `false` | A program and its arguments that prints the idle time in seconds. |
| `idle_platform` | `false` | The platform of the Rex apps that `idle_command` measures, such as `"macos"`. `false` for any. |
| `watch` | `true` | Whether to run the watcher. Without it, savers only start from the actions. |
| `rex_cli` | `false` | The path of the `rex` CLI, when the watcher can't find it. |
| `state_dir` | `~/.local/state/rex/screensaver`, or `%LOCALAPPDATA%\rex\state\screensaver` on Windows | Where the watcher keeps its token and log. |

An option that doesn't exist, or has the wrong shape, stops the config load with a message that names it.

### A saver over each pane

With `cover = "panes"`, each pane in the window gets a saver of its own, so your layout still shows:

```lua
opts = { cover = "panes", saver = "random" }
```

- When `saver` is `"random"` or a list, the savers are shuffled and dealt out to the panes, starting over when they run out. With one name, every pane gets that saver, each playing its own way.
- They wake together, unless you [say otherwise](#savers-that-wake-on-their-own). Touching one closes them all, and the focus goes back to the pane you were in.
- Your own floating panes get savers too, unless they are minimized. The panes hidden behind a zoomed one get none, but a floating pane goes back to its own size first, since Rex ends its zoom when a saver takes the focus.
- Each saver is a program of its own, so a window with many panes takes more of the CPU.
- `dvd` needs a pane larger than its logo, which is 25 columns by 9 rows. In a smaller one the logo is cut off and stays put.
- On Windows, or started by hand on another host, a saver that is a [program](#any-terminal-program) relies on the watcher to close the others. Where there is none, quitting it closes only that one. **Stop Screensaver** closes the rest. A [Rex block](#a-rex-block) relies on the watcher everywhere.

### Savers that wake on their own

With `wake_all = false`, a saver stays up until you touch that one, so you can work in one pane while the others stay covered:

```lua
opts = { cover = "panes", wake_all = false, wake = { "key", "click" } }
```

- A key or a click closes the saver with the focus. For any other, click it twice: the first click only gives it the focus. Either way you land in the pane under it.
- Leave `"move"` out of `wake`, as above, or the pointer closes every saver it crosses.
- Input anywhere else, in another pane or another app, leaves the savers up. **Stop Screensaver** closes them all.
- Going idle again covers the panes that are bare, from a new shuffle, so a saver that is still up can turn up twice. Idle time is for the whole machine, so a pane you aren't using stays bare while you work in another.
- A saver and its pane are resized together, whichever one you drag, and the saver closes with its pane. Where the pane can't follow, as at the edge of the window, the saver goes back once you let go. Zooming a pane closes the savers over the ones it hides. This takes the watcher, and doesn't reach other hosts.
- A saver that is a [program](#any-terminal-program) closes on its own quit keys, and nothing else. On Windows and other hosts, Rex picks the pane that gets the focus then.
- A saver that is a [Rex block](#a-rex-block) closes when its plugin says so, and nothing else. The watcher then gives the focus to the pane under it.
- With `cover = "window"`, this is for each session: the one you touch wakes, and the others stay covered.

### Observing viewers

Set `observe_viewers = true` to see when the watcher would pause and resume a saver. This only writes to `watcher.log`. The saver keeps running. See the [test results](docs/viewer-observer.md).

With `sessions = "attached"`, the watcher follows new idle launches on its own server. It skips manual starts, savers inherited on reload, other servers and `sessions = "all"`. It counts attached Rex apps from every platform per session. A connected app may be hidden. An old connection marked `lost` can still have a size request after the window closes.

The watcher checks membership after connection events and every three seconds while observing. After ten seconds with no apps it checks again and logs `would pause`. A return before that check cancels the timer. A return afterward logs `would resume`. An unavailable count cancels a pending pause. The watcher stops observing a session when its last tracked saver closes or wakes.

### Pausing a command saver

With `sessions = "attached"`, pausing is on by default for commands that declare `pause_file = true` in their saver entry. Set `pause_unseen = false` to disable it. Setting `observe_viewers = true` always selects logging only. Commands without the declaration receive no pause file. Hubble HD needs both the updated Lua registration and a compatible Rust executable. The v0.1.0 executable ignores the signal.

The watcher passes a unique absolute path under the default state directory to each new cooperative local idle command. Use an absolute `state_dir` if you override it. Before requesting a pause, the watcher checks that the same saver block still exists in that session. It refreshes an empty file every three seconds while no apps are attached. On return, uncertainty, or dismissal it releases the signal. The consumer should keep the last frame visible, continue accepting input and resume when the file disappears or reaches eight seconds old. This also recovers if the watcher dies. A log entry confirms a request, not that the program honored it.

Lua savers, manual starts, inherited blocks, other servers and `sessions = "all"` are excluded. So are [Rex blocks](#pausing-a-rex-block), which don't need this. A hidden app that stays connected still counts as a viewer. See [the measurements](docs/viewer-observer.md#cooperative-pause).

### Pausing a Rex block

The watcher only knows which apps are attached to a session. Rex.app attaches to every session, whichever one you have selected. So a command saver in a session you aren't looking at keeps drawing.

A saver that is a [Rex block](#a-rex-block) can do better. Rex tells the block's plugin when no app has the block open, and the plugin can stop drawing until one does.

- With Rex.app, this also covers an app that has another session selected.
- A block in a session that nobody has selected doesn't start its program until someone selects it.
- It still doesn't cover a hidden tab, a pane behind a zoomed one, a minimized window or a hidden app. Rex.app keeps the block open in all of those.

This is up to the plugin. The watcher gives a block no pause file and asks nothing of it, and `pause_unseen` doesn't change that.

### What wakes a saver

`wake` takes one kind of input, or a list of them:

| Kind | Input |
| --- | --- |
| `"key"` | Any key |
| `"click"` | Any mouse button |
| `"scroll"` | The wheel, or a scroll on a trackpad |
| `"move"` | The pointer moving |

To keep a saver up when the mouse is bumped:

```lua
opts = { wake = { "key", "click" } }
```

With `wake_all = false`, only input in a saver's own pane counts, and the pointer has to move 3 columns or 2 rows. Otherwise:

- On macOS, this covers input anywhere on the Mac, whichever app has the focus.
- On Windows, this covers input anywhere on the PC for the list above, and for any other list with all three of `"key"`, `"click"`, and `"scroll"`. Windows only tells a moved pointer from the rest, so a shorter list only covers input in the saver's own pane.
- With `idle_command`, which gives one number for all input, a list without all four kinds only covers input in the saver's own pane.

Either way:

- `wake` doesn't change what keeps a saver from starting: moving the pointer still counts as being there.
- A program or a Rex block run as a saver also closes on its own quit keys, whatever `wake` says.

## Sessions on other hosts

A session on another host, such as a Linux server, gets a saver from **Start Screensaver** like any other. Nothing has to be installed there: the saver travels with the pane that runs it.

For savers on idle too, name the hosts, by the labels that `rex hosts` lists:

```lua
opts = { hosts = { "build", "lab" } }
```

- Going idle here starts a saver in each session that this machine's Rex app has open on those hosts. Other people's sessions there are left alone.
- Coming back closes them all, wherever you touched first. With `wake_all = false`, each stays up until you touch it.
- The watcher connects to each host when you go idle. Only name hosts that let you in without asking, such as with an SSH key that needs no touch or passphrase. Otherwise the prompt comes up while you are away.
- A host that can't be reached is noted in the log and skipped.
- A saver that is a [program](#any-terminal-program) runs on the host, which may not have it. On idle, hosts get one of the Lua savers from your `saver` option instead, or `dvd`.
- A saver that is a [Rex block](#a-rex-block) stays on this server. Hosts get a Lua saver in its place in the same way, and choosing the block by name there is an error.
- **Stop Screensaver** closes the savers on the host whose session you run it in.

## Windows

The plugin works the same on Windows. One setup needs a step more: if you installed the Rex server as a Windows service with `rex server install`, it isn't on your desktop and can't see when you are idle. The watcher's log says so. Either:

- Run this once from the plugin's directory, signed in as yourself. It starts a small reporter, now and each time you sign in, that keeps how long you have been idle in a file for the watcher. It records nothing else.

  ```powershell
  powershell -ExecutionPolicy Bypass -File windows\idle-reporter.ps1
  ```

  To turn it off, run it again with `-Remove`.

- Or run the server on your desktop instead, with `rex server install --user`.

Starting savers from the actions needs neither.

## Adding a saver

### A Lua saver

Put a file in `~/.config/rex/screensavers/`. Its name is the saver's name. It returns a table with a `frame` function that draws one frame:

```lua
-- ~/.config/rex/screensavers/pulse.lua
local Kit = require("screensaver.kit")

return {
  fps = 10,
  frame = function(screen)
    local text = "rex"
    local x = math.floor((screen.columns - #text) / 2) + 1
    local y = math.floor(screen.rows / 2) + 1
    screen:put(x, y, text, Kit.hsl(screen.tick * 12))
  end,
}
```

Try it without waiting for idle:

```sh
rex do screensaver_start name=pulse
```

The table can have:

| Field | Description |
| --- | --- |
| `frame(screen, state)` | Required. Draws one frame. |
| `start(screen)` | Called once, before the first frame. What it returns is the `state` that `frame` gets. |
| `fps` | Frames a second, from 1 to 60. Defaults to 15. |
| `retained` | `true` keeps what was drawn from frame to frame. By default each frame starts from an empty screen. |
| `background` | The color behind the saver, such as `0x000000`. Left out, the saver sits on the terminal's own background. |

`screen` is the terminal as a grid of cells:

| Field | Description |
| --- | --- |
| `screen.columns`, `screen.rows` | The size in cells. It changes when the window does. |
| `screen.tick` | The frame being drawn, from 1. |
| `screen.seconds` | Time since the saver started. |
| `screen.resized` | `true` on the first frame and on the first frame after the size changes. |
| `screen.background` | The color behind every cell. It starts as the saver's `background`, and a saver can change it. `nil` is the terminal's own. |
| `screen:put(x, y, text, color)` | Draws text from column `x`, row `y`, both from 1. A space erases its cell. `color` is optional. |
| `screen:pixel(x, y, color)` | Draws a square pixel. There are two to a cell, so the grid is `columns` wide and twice `rows` tall. Without a `color`, erases it. |
| `screen:dot(x, y, color)` | Draws a finer dot, in braille: the grid is twice `columns` wide and four times `rows` tall. The dots in a cell share the last color drawn there. Without a `color`, erases it. |
| `screen:clear()` | Erases every cell. For `retained` savers. |

Only the cells that changed are written to the terminal, so a saver can redraw everything each frame.

A saver with a `background` should give its text a color too. Text without one is in the terminal's own text color, which may not show on it.

A cell holds text, pixels, or dots, whichever was drawn there last.

The rest of the library is in `screensaver.kit`, which any saver can load with `local Kit = require("screensaver.kit")`:

| Function | Returns |
| --- | --- |
| `Kit.hsl(hue, saturation, lightness)` | A color, from a hue in degrees and two numbers from 0 to 1. |
| `Kit.gradient(stops, count)` | A list of `count` colors that run smoothly through the `stops`. |
| `Kit.rgb(color)` | A color's red, green, and blue, from 0 to 255. |
| `Kit.bounce(position, direction, max, speed)` | One axis of something that bounces: its next position and direction, and whether it hit a wall. |
| `Kit.glyphs(text)` | A list of the characters in some text. |

Here they are together, as a comet that circles the window with a fading tail:

```lua
-- ~/.config/rex/screensavers/comet.lua
local Kit = require("screensaver.kit")

local TAIL = Kit.gradient({ 0xFFFFFF, 0x3080FF, 0x000018 }, 40)

return {
  fps = 30,
  background = 0x000000,
  frame = function(screen)
    local middle_x, middle_y = screen.columns / 2, screen.rows
    for back = #TAIL, 1, -1 do
      local angle = (screen.tick - back) / 20
      screen:pixel(middle_x + math.cos(angle) * middle_x * 0.8, middle_y + math.sin(angle) * middle_y * 0.8, TAIL[back])
    end
  end,
}
```

The [savers that ship](lua/screensaver/savers) are written the same way, so they make good starting points: `fire` draws pixels, `matrix` draws text, and `pipes` is a short `retained` one.

A saver that raises an error shows the error in its pane until you press a key.

### Any terminal program

Name a program in the `savers` option. It runs in the floating pane through your login shell:

```lua
opts = {
  saver = { "starfield", "bonsai" },
  savers = {
    bonsai = { command = { "cbonsai", "--screensaver" } },
    mine = "~/src/savers/mine.lua",
    dvd = false,
  },
}
```

A string is the path of a Lua saver, and `false` hides a saver. The watcher closes a command saver when you are active again, unless `wake_all` is `false`. Between that and whatever key the program itself quits on, it wakes like any other, as long as idle time can be measured.

These all make good savers, and are in Homebrew:

| Program | What it draws | `command` | Quits on |
| --- | --- | --- | --- |
| [`asciiquarium`](https://robobunny.com/projects/asciiquarium/html/) | A fish tank | `{ "asciiquarium" }` | `q` |
| [`astroterm`](https://github.com/da-luce/astroterm) | The night sky, with constellations | `{ "astroterm", "--color", "--constellations", "--unicode", "--speed", "1000", "--quit-on-any" }` | Any key |
| [`cbonsai`](https://gitlab.com/jallbrit/cbonsai) | Bonsai trees growing | `{ "cbonsai", "--screensaver" }` | Any key |
| [`cmatrix`](https://github.com/abishekvashok/cmatrix) | Falling green characters | `{ "cmatrix", "-s" }` | Any key |
| [`lavat`](https://github.com/AngelJumbo/lavat) | A lava lamp | `{ "lavat", "-c", "red" }` | `q` or Escape |

For `astroterm`, add `"--city"` and a city's name for the sky above it.

### A Rex block

A Rex plugin can add block types of its own. Name one in the `savers` option, and it plays in the floating pane in place of a terminal:

```lua
opts = {
  saver = "hubble",
  savers = {
    hubble = { block = "dev.swiber.hubble.field", options = { seed = 101 }, title = "Hubble" },
  },
}
```

| Field | Description |
| --- | --- |
| `block` | Required. The full name of the block type, which has at least three parts with dots between them. |
| `options` | The block's options. Rex passes them to the plugin as they are, and the plugin says what they can be. |
| `title` | The name to show in the list of savers. |

A saver has a `block`, a `command` or a `path`, and only one of them.

Use a block when a plugin offers one for what you want to show. Its plugin hears when no app has the block open and can [stop drawing](#pausing-a-rex-block). A terminal program can only be told that [no app is attached](#pausing-a-command-saver). This example is the Hubble block from [hubble.rex](https://github.com/kevinswiber/hubble.rex).

Your Rex config has to load the plugin. To see the block types your server has:

```fish
rex block types
```

- A block closes on the keys its plugin chooses. The watcher also closes it when you are active again, unless `wake_all` is `false`.
- A block type your server doesn't have is an error that names the saver and the type. You see it when you start the saver yourself. When you go idle it goes in `watcher.log`.
- With `cover = "panes"`, a saver whose block type is missing is left out, and the others cover its panes.

### Omarchy's screensaver

[Omarchy](https://omarchy.org)'s screensaver animates text with [`ttfx`](https://github.com/omacom/ttfx), which has dozens of effects. `ttfx` plays one effect and exits, so [`examples/ttfx`](examples/ttfx) has a script that plays them one after another, in random order, until you press a key.

1. Install `ttfx`, which needs a [Rust toolchain](https://rustup.rs):

   ```sh
   cargo install --git https://github.com/omacom/ttfx --tag v0.5.1 --locked
   ```

2. Copy `ttfx.sh` and `ttfx.txt` from [`examples/ttfx`](examples/ttfx) to `~/.config/rex/screensavers/`.
3. Add the saver to your options:

   ```lua
   opts = {
     saver = { "dvd", "ttfx" },
     savers = {
       ttfx = {
         title = "Omarchy (ttfx)",
         command = { "/bin/sh", os.getenv("HOME") .. "/.config/rex/screensavers/ttfx.sh" },
       },
     },
   }
   ```

4. Reload your Rex config, and try it with `rex do screensaver_start name=ttfx`.

`ttfx.txt` is the text it animates, so put your own words or ASCII art there. To play only some effects, name them in `TTFX_EFFECTS`:

```lua
command = { "/usr/bin/env", "TTFX_EFFECTS=matrix beams", "/bin/sh", os.getenv("HOME") .. "/.config/rex/screensavers/ttfx.sh" },
```

## Idle detection

Rex has no idle signal of its own yet, so each platform answers through a provider in [`idle.lua`](lua/screensaver/idle.lua):

| Provider | Platform | How |
| --- | --- | --- |
| `mac` | macOS | The HID system's idle time, from `ioreg`. The same clock the system screen saver uses. When `wake` leaves something out, `osascript` says how long ago each kind of input was. |
| `windows` | Windows | The time of the last input, from a small PowerShell helper that runs beside the watcher. Where the server is a [service](#windows), from the idle reporter. |
| `command` | any | The `idle_command` option. |

With `idle = "auto"`, `idle_command` is used if set, then `mac` or `windows`. On a machine where none applies, the watcher still runs, and savers start from the actions and wake on a key.

To cover another machine today, give it any program that prints how many seconds the person has been idle:

```lua
opts = { idle_command = { "/path/to/idle-seconds" } }
```

To add a platform for good, add a provider to `idle.lua`. The start and wake rules in [`policy.lua`](lua/screensaver/policy.lua) only see a number of seconds, so an idle event from Rex itself would slot in the same way.

## Limits

- On Windows with Rex 1.0.1, a console window may flash when the config loads. Newer versions keep it hidden.
- On macOS and Windows, any pointer movement wakes the saver, however small, unless [`wake`](#what-wakes-a-saver) leaves `"move"` out or `wake_all` is `false`.
- A Lua saver draws in cells: block characters and 24-bit color, no images.
- A Rex block knows nothing of the panes and savers around it. When it closes itself, the watcher closes the other savers and gives the focus back. With `watch = false` it closes alone, and Rex picks the pane that gets the focus. **Stop Screensaver** closes the rest.
- Rex also picks that pane, watcher or not, when you start a block over the whole window yourself and close it with a key. It does the same for a [program](#any-terminal-program) that ends itself with `cover = "window"`. In a window with several panes, that may not be the one you were in.
- A saver that you run in a pane of your own is only noticed on macOS and Linux, in a session on this machine, and when it was started the way its `command` says, with the same arguments first. A `command` that starts with `env` is known by the command `env` runs. On Windows, and in a session on another host, the idle saver covers it.

## Development

```sh
tests/run.sh              # every runtime: luajit, lua, and rex
tests/integration.sh      # only the integration test
tests/panes.sh            # only the one for savers over panes
tests/blocks.sh           # only the one for savers that are Rex blocks
pwsh tests/integration.ps1  # the integration test on Windows
stylua . && luacheck . && lua-language-server --check . --checklevel=Warning
```

- `tests/logic_spec.lua` tests the code that never calls Rex: the screen, input, the idle policy and providers, options, the saver registry, savers started by hand, and the savers that ship.
- `tests/setup_spec.lua` tests `setup()` and the actions against a stand-in for Rex's Lua API.
- `tests/scripts_spec.lua` tests the scripts that run beside a server and in its panes, against a stand-in too.
- `tests/integration.sh` starts a scratch Rex server with a made-up idle clock, and a second one that stands in for another host, and checks that savers start, draw, wake, and stay away. `tests/panes.sh` does the same for savers over panes, and `tests/blocks.sh` for savers that are Rex blocks, with the small plugin in `tests/block/`. Where Rex can't load plugins like that, `tests/blocks.sh` says so and stops. None of them talks to your own Rex server. `tests/integration.ps1` is a shorter version for Windows, where the other tests don't run.

`tests/config.lua` loads your checkout, to try an action in your own session without installing anything:

```sh
rex do tests/config.lua --action screensaver_start
```

To watch a saver in the terminal you are in:

```sh
rex do lua/screensaver/run.lua saver=dvd
```

| Path | What's there |
| --- | --- |
| `lua/screensaver/init.lua` | `setup()`, the actions, and starting the watcher |
| `lua/screensaver/watch.lua` | The watcher script: idle start, wake |
| `lua/screensaver/host.lua`, `bundle.lua` | Savers on another host: the script that shows them, and packing a saver to send there |
| `lua/screensaver/run.lua`, `leave.lua` | The script that runs a Lua saver in its pane, and what a saver does on its way out, or the watcher does for a Rex block |
| `lua/screensaver/pane.lua`, `layout.lua` | Opening, finding, and closing the floating panes, and where they go |
| `lua/screensaver/byhand.lua` | Finding savers that someone runs in a pane of their own |
| `lua/screensaver/policy.lua`, `idle.lua`, `idle.ps1` | When to start and wake, and where idle time comes from |
| `lua/screensaver/platform.lua`, `tty.lua`, `launch.ps1` | What differs on Windows: paths, the terminal, and starting the watcher |
| `windows/idle-reporter.ps1` | Idle time for a server that runs as a [Windows service](#windows) |
| `lua/screensaver/screen.lua`, `input.lua`, `kit.lua` | What a saver draws on, what the terminal sends back, and helpers |
| `lua/screensaver/registry.lua`, `options.lua` | Which savers there are, and the options |
| `lua/screensaver/savers/` | The savers that ship |
| `examples/ttfx/` | The script and text for [Omarchy's screensaver](#omarchys-screensaver) |
| `meta/` | lua-language-server stubs for Rex's Lua API. Never loaded at runtime. |

## License

MIT License. See [LICENSE](LICENSE).
