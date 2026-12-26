<div align="center">

# tinymd

**A tiny, accurate Mega Drive / Genesis emulator in Zig, for the desktop and the browser.**

</div>

## Features

- **Small**: about 0.7 MB on Linux with the system's SDL3, 1.9 MB on Windows with SDL3 built in, 58 KB of WebAssembly.
- **Accurate**: passes public CPU test suites, a gate level YM2612 comparison and its own test ROMs (see [Accuracy](#accuracy)).
- **Japanese, American and European consoles**, picked from the ROM's header or by hand.
- **Saves**: battery saves and save states, next to the ROM on desktop and in IndexedDB on the web. The desktop player has ten slots per game with pictures, can resume a game where you left it and copies the saves to a WebDAV folder like Nextcloud (with `curl`).
- **Time** (desktop): rewind for several minutes, play from 25% to 400%, step frame by frame, and hide the lag of a game with run-ahead.
- **Two players** in the browser with 3 or 6-button controllers; up to eight on the desktop with multitaps, the mouse, light guns and other devices, on gamepads or the keyboard.
- **Debugger** (desktop): step, breakpoints, trace and profiler for both processors, memory, video and sound panels, and a port for GDB.

## Usage

Run `tinymd game.bin` or drop a ROM on the window. In the browser, drop a ROM on the page or pick one: `.bin`, `.md`, `.gen`, `.smd`, or packed in a `.zip` or `.gz`. Phones and tablets get a touch pad with 3 or 6 buttons.

The desktop player also opens `.7z` archives. A patch next to `game.bin` is applied when the game opens, without changing
the file: the first one found of `game.bps`, `game.bin.bps`, `game.ups`, `game.bin.ups`, `game.ips` and `game.bin.ips`.

| Key | Action |
|---|---|
| Arrows | D-pad |
| Z X C | A B C |
| A S D | X Y Z |
| Enter, right Shift | Start, Mode |
| Esc, or Back + Start on a gamepad | Menu: region, controller, borders, scaling, volume |
| F5, F8 | Save and load the state |

The desktop player has more of them:

| Key | Action |
|---|---|
| F6, F7 | Previous and next save state slot |
| Shift + F5, Shift + F8 | Undo the last save or deletion, undo the last load |
| Backspace, Tab | Rewind and fast forward while held |
| P, comma, period | Pause, previous frame, next frame |
| Minus, equals | Slower, faster |
| F11 | Fullscreen |

## Build

Zig 0.17.1 and SDL3 come from `shell.nix` (with direnv, or `nix-shell`):

```sh
zig build --release=small                             # zig-out/bin/tinymd
zig build --release=small -Dtarget=x86_64-windows     # zig-out/bin/tinymd.exe
zig build web                                         # zig-out/web
zig build mcp --release=small                         # zig-out/bin/tinymd-mcp
```

Cross-compiling to macOS also needs Apple's SDK: `-Dmacos_sdk=/path/to/MacOSX.sdk`.

## Homebrew

The menu Debug has panels for people who write games. Messages shows the text of SGDK's `KLog` and the mistakes a console
wouldn't forgive, like a DMA that crosses a 128 KB border. Symbols reads the names next to the ROM (`game.elf`,
`game.sym`, SGDK's `symbol.txt`), can reload the game after each build, and opens a port for GDB:

```sh
gdb-multiarch game.elf -ex "target remote 127.0.0.1:2345"
```

`tinymd-mcp` gives the same debugger to a coding agent, without a window: an [MCP](https://modelcontextprotocol.io/) server on
stdio that runs a ROM until a condition, plays pad scripts, reads and patches memory, takes screenshots, profiles and traces.
The same state and the same inputs always give the same cycles.

```json
{ "mcpServers": { "tinymd": { "command": "/path/to/tinymd-mcp" } } }
```

## Embedding

Serve `zig-out/web` from any static host and put the player in a page. The ROM is only downloaded after a click on Play:

```html
<iframe src="/tinymd/?rom=game.bin&poster=title.png" allow="fullscreen; gamepad; autoplay"></iframe>
```

`rom` and `poster` are URLs, relative to the player. `region` is optional: 1 for Japan, 2 for USA, 3 for Europe. A ROM
on another domain needs CORS headers.

## Accuracy

| Step | What it checks |
|---|---|
| `zig build test-m68k` | the 68000 against [SingleStepTests](https://github.com/SingleStepTests/m68000), down to each bus access |
| `zig build test-z80` | the Z80 against [SingleStepTests](https://github.com/SingleStepTests/z80), zexdoc and [zexall](https://github.com/agn453/ZEXALL) |
| `zig build test-ym` | the YM2612 and YM3438, clock by clock, against the gate level core of [Nuked-MD](https://github.com/nukeykt/Nuked-MD) |
| `zig build rom` | builds the two test ROMs of `test/rom/`, which also run on other emulators |

The first three read their data from `refs/`, which isn't in this repository:

```sh
git clone https://github.com/SingleStepTests/m68000 refs/tests/m68000
git clone https://github.com/SingleStepTests/z80 refs/tests/z80
git clone https://github.com/agn453/ZEXALL refs/tests/zexall
git clone https://github.com/nukeykt/Nuked-MD refs/emu/Nuked-MD
```

After `zig build rom`, `headless` runs the test ROMs without a window: 233 hardware tests, then scenes compared with the
pictures of BlastEm, Genesis Plus GX and Nuked-MD:

```sh
zig build headless -- zig-out/tinymd-test.bin 3000
zig build headless -- zig-out/tinymd-render.bin scenes test/rom/render.ref
```

## Layout

- `src/md.zig`: the console, its buses and cartridge. `src/port.zig`: the controllers.
- `src/m68k.zig`, `src/z80.zig`, `src/vdp.zig`, `src/ym2612.zig`, `src/psg.zig`: one chip each.
- `src/desktop/`: the desktop player, its interface in `ui/`. `src/debug/`: what its Debug menu shows.
- `src/web.zig` and `web/index.html`: the web player.
- `src/mcp/`: the MCP server.
- `test/`: the test runners and the test ROMs.

## Credits

tinymd exists because other people studied this console for decades and shared what they found.

These files adapt code from other projects:

| File | From | Author | License |
|---|---|---|---|
| `src/vdp.zig` | [BlastEm](https://www.retrodev.com/blastem/): slot map, FIFO, DMA, rendering | Michael Pavone | GPL-3.0-or-later |
| `src/md.zig` | BlastEm: bus timing, memory refresh | Michael Pavone | GPL-3.0-or-later |
| `src/port.zig` | BlastEm: answer times of the pads, taps and mouse | Michael Pavone | GPL-3.0-or-later |
| `src/port.zig` | [NES_MiSTer](https://github.com/MiSTer-devel/NES_MiSTer): Miracle Piano | GreyRogue | GPL-3.0-or-later |
| `src/ym2612.zig` | port of [Nuked-OPN2](https://github.com/nukeykt/Nuked-OPN2) | Alexey Khokholov (Nuke.YKT) | LGPL-2.1-or-later |
| `src/ym2612.zig` | [Nuked-MD](https://github.com/nukeykt/Nuked-MD): stage timing | Nuke.YKT | GPL-2.0-or-later |
| `src/m68k.zig` | [MAME](https://github.com/mamedev/mame): BCD arithmetic | Olivier Galibert | BSD-3-Clause |
| `src/m68k.zig` | exact DIVU and DIVS cycle counts | Jorge Cwik | GPL-2.0-or-later |
| `src/z80.zig` | [Z80](https://github.com/redcode/Z80): flags of repeated block instructions | Manuel Sainz de Baranda y Goñi | LGPL-3.0-or-later |
| `test/rom/font.s` | [kbd](https://kbd-project.org/): Latin-1 console font | H. Peter Anvin | GPL-2.0-or-later |

Others gave the measurements and tests it relies on:

- **Nemesis** (Roger Sanders), for his VDP and HV counter measurements on [SpritesMind](https://gendev.spritesmind.net/forum/),
  and [Exodus](https://github.com/RogerSanders/Exodus), whose hardware tests many cases of the test ROM follow.
- **jsgroth**, for the time a Z80 access to the 68000's bus takes and the pace of the mouse and XE-1AP, found for [jgenesis](https://github.com/jsgroth/jgenesis).
- **Jorge Cwik**, for the interrupt timing of [fx68k](https://github.com/ijor/fx68k).
- **Eke-Eke**, for the controller timing in [Genesis Plus GX](https://github.com/ekeeke/Genesis-Plus-GX).
- **Ben Ryves**, for his study of the circuit inside the [Menacer](https://benryves.com/journal/3763156).
- **TmEE**, for the [colour levels](https://gendev.spritesmind.net/forum/viewtopic.php?t=2188) of the VDP.
- **David Banks**, for the [undocumented flags](https://github.com/hoglet67/Z80Decoder/wiki/Undocumented-Flags) of the Z80.
- **Charles MacDonald**, [Plutiedev](https://plutiedev.com/), the [Mega Drive Wiki](https://md.railgun.works/),
  [SMS Power](https://www.smspower.org/), **Bart Trzynadlowski** and the authors of Yacht, for their documentation.
- **[SingleStepTests](https://github.com/SingleStepTests)** and **Frank D. Cringle**'s ZEXALL, for the CPU tests.

The desktop player uses [SDL3](https://www.libsdl.org/), built for Windows and macOS with
[Carl Åstholm's package](https://github.com/castholm/SDL), [Dear ImGui](https://github.com/ocornut/imgui) (Omar Cornut, MIT)
and the fonts [Rubik](https://github.com/googlefonts/rubik) and [JetBrains Mono](https://github.com/JetBrains/JetBrainsMono) (OFL-1.1).

## License

Released under the [AGPL-3.0](LICENSE). The adapted parts listed above keep their own licenses, in
[`LICENSES/`](LICENSES). tinymd is an unofficial project, not affiliated with Sega.
