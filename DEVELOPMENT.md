# AwesomeDisplay — development notes

Display control for macOS, built from the ground up against Apple's private
display APIs. Hardware brightness over DDC/CI, HiDPI on monitors that macOS
says cannot have it, virtual screens, hidden resolutions, gamma dimming,
custom EDIDs and display arrangement — all from a library and a CLI.

The starting point was a private study of which Apple APIs BetterDisplay
calls. None of its code is here: every mechanism was re-derived from the
public behaviour of the private APIs themselves, and several widely-repeated
details turned out to be wrong on current macOS and were re-measured against
public counterparts. Those working files are deliberately not in this
repository -- decompiled output from someone else's commercial binary is a
derivative work of it, which writing your own implementation against Apple's
APIs is not.

```
swift build -c release
./.build/release/awesomedisplay doctor
```

## Why a CLI first

Every feature is one subcommand. That is what makes them individually
testable: you can verify hidden-resolution enumeration without a menu bar,
without a settings panel, and without having built anything else. The core
logic lives in `AwesomeDisplayCore`, so a menu-bar app is a front end over the
same library rather than a rewrite.

## Build order

Each step is independently testable, and each depends only on the ones above it.

### Phase 0 — foundation

| # | Feature | Status | How to test it |
|---|---------|--------|----------------|
| 0 | SwiftPM package: core library + CLI | ✅ | `swift build && awesomedisplay --version` |
| 1 | Private-API layer and availability report | ✅ | `awesomedisplay doctor --verbose` — probes 38 symbols |
| 2 | Display enumeration and stable identity | ✅ | `awesomedisplay list --verbose`, cross-check against System Settings |

Symbols are resolved with `dlsym`, not `@_silgen_name`. A symbol Apple removes
becomes `nil` instead of a process that will not launch, which is also what
makes `doctor` possible.

### Phase 1 — read-only

| # | Feature | Status | How to test it |
|---|---------|--------|----------------|
| 3 | Hidden resolutions and refresh rates | ✅ | `awesomedisplay modes --hidden` |
| 4 | EDID read and parse | ✅ | `awesomedisplay edid`, `swift test --filter EDIDParserTests` |

"Hidden" is not a guess from flag bits: a mode is hidden when the window
server has it and `CGDisplayCopyAllDisplayModes` does not. On a 3440×1440
ultrawide that is ten modes, including a full 2× one.

### Phase 2 — DDC/CI

| # | Feature | Status | How to test it |
|---|---------|--------|----------------|
| 5 | `IOAVService` lookup per display | ✅ | `awesomedisplay ddc probe` |
| 6 | DDC/CI packet layer, serial bus queue, retries | ✅ | `swift test --filter DDCPacketTests` |
| 7 | VCP codes and MCCS capability parsing | ✅ | `awesomedisplay ddc caps` |
| 8 | Hardware brightness, contrast, volume, input | ✅ | `awesomedisplay ddc set brightness 50%` |

**Many monitors take commands and never answer them.** DDC/CI writes are
fire-and-forget; reads need the panel to compose a reply, and plenty never do.
Such a display is still fully controllable — brightness, contrast, volume and
input switching all apply — so `ddc probe` reports it as `write-only` rather
than as a failure, and the current value is remembered on this side because
the panel will not report it. Gating DDC on a successful read, which is the
obvious implementation, silently downgrades a working monitor to gamma
dimming.

`ddc probe` separates that from genuine failure by reading the EDID EEPROM at
chip `0x50`, which cannot refuse. A null message means the command processor
is present and parsing; a working EEPROM read with no null message means the
bus is fine but nothing is listening for commands.

### Phase 3 — brightness everywhere

| # | Feature | Status | How to test it |
|---|---------|--------|----------------|
| 9 | `DisplayServices` brightness (built-in, Apple panels) | ✅ | `awesomedisplay brightness 50 -d builtin` |
| 10 | One control that picks a mechanism per display | ✅ | `awesomedisplay brightness --all` |
| 11 | Gamma-table dimming and colour adjustment | ✅ | `awesomedisplay color dim 70 --seconds 5` |
| 12 | Dark-overlay window fallback | ⬜ | not built — gamma covers the same ground |
| 13 | Night Shift, True Tone, framebuffer colour remap | ✅ | `awesomedisplay color`, `color nightshift 60` |

Mechanism is chosen by trying, not by trusting capability flags: plenty of
displays advertise DDC and do not answer. Crucially, "does not answer" is not
the same as "cannot be controlled" — see the write-only note above.

### Phase 4 — virtual screens and HiDPI

| # | Feature | Status | How to test it |
|---|---------|--------|----------------|
| 14 | Virtual displays, saved and switchable | ✅ | `awesomedisplay dummy add -r 1920x1080`, then toggle in the app |
| 15 | HiDPI on a display that lacks it | ✅ | `awesomedisplay hidpi enable --seconds 10` |
| 16 | Persistent HiDPI via display override plists | ✅ | `awesomedisplay hidpi override` (dry run by default) |

### Phase 5 — geometry and arrangement

| # | Feature | Status | How to test it |
|---|---------|--------|----------------|
| 17 | Resolution and refresh-rate switching | ✅ | `awesomedisplay modes set 1920x1080` |
| 18 | Rotation, underscan, HDR toggle | ✅ | `awesomedisplay display rotate 90` |
| 19 | Display on/off, mirroring, layout save/restore | ✅ | `awesomedisplay display save home` |
| 20 | XDR reference presets | ✅ | `awesomedisplay display presets` |

### Phase 6 — EDID injection

| # | Feature | Status | How to test it |
|---|---------|--------|----------------|
| 21 | Custom EDID, non-destructive | ✅ | `awesomedisplay edid apply custom.bin` |
| 22 | Destructive EDID write to panel EEPROM | ⛔ | deliberately not implemented |

Feature 21 uses `IOAVServiceSetVirtualEDIDMode`, which changes what macOS
believes about a display without touching it. Feature 22 would write to the
monitor's own EEPROM — the one operation here that can permanently brick a
display — so it is left out rather than hidden behind a flag.

### Phase 7 — app and integration

| # | Feature | Status | How to test it |
|---|---------|--------|----------------|
| 23 | Menu-bar app over the same core | ✅ | `./Scripts/build-app.sh --install && open -a AwesomeDisplay` |
| 24 | Media-key interception driving DDC brightness | ⬜ | native OSD is built, the event tap is not |
| 25 | Picture-in-picture and screen streaming | ⬜ | |
| 26 | HTTP server, URL scheme, App Intents | ⬜ | the app does respond to distributed notifications |
| 27 | Settings persistence, launch at login | ⬜ | arrangements, panel state and virtual displays persist already |

## The menu-bar app

```
./Scripts/build-app.sh --install
open -a AwesomeDisplay
```

Click the sun in the menu bar. Each display gets a brightness slider, and
behind a chevron its resolution, rotation and HiDPI switch. Below them are the
settings macOS applies to every display at once, because they genuinely cannot
be aimed at one.

**The slider says what it is actually doing.** Every display utility shows the
same slider whether it is driving the backlight or faking it with a gamma
table. Here the fill colour carries that: teal is the real backlight, amber is
software dimming. The label underneath names the mechanism, so a monitor that
quietly refuses DDC is visible rather than mysterious.

**Being resident is the point.** Gamma tables and virtual displays belong to
the process that created them, so the CLI has to hold a terminal open for
`color dim` and `dummy create`. The app does not: it is already running, so
software dimming and a HiDPI mirror simply stay on until you turn them off.

**Virtual displays are saved, not just created.** A configuration and a
connection are different things: the first is written down, the second only
exists while a process holds it. So the app keeps a list of virtual displays
with a switch each, reconnects whatever was on when it launches, and gives
each one a fixed serial — a virtual display that comes back with a new serial
is a *different* display to macOS, which loses its place in the arrangement.
`dummy on` and `dummy off` from the CLI edit the same list and the running app
picks the change up immediately.

The app has no Dock icon (`LSUIElement`, and `.accessory` set in code so an
unbundled build behaves the same). It also answers three distributed
notifications, which is the only way to reach a menu-bar app without a mouse:

```
pro.awesomedisplay.showPanel
pro.awesomedisplay.hidePanel
pro.awesomedisplay.showDiagnostics
```

Diagnostics is `doctor` in a window: every private symbol, whether this macOS
build still has it, and which feature goes away if it does not.

## Things that are not obvious

Each of these cost a measurement, and each is wrong in at least one place on
the internet.

**The window server's mode struct is 212 bytes, not 260.** The layout in old
`CGSInternal` headers no longer matches. Every field here was confirmed
against a public counterpart — `flags` against `CGDisplayModeGetIOFlags`,
`modeNumber` against `CGDisplayModeGetIODisplayModeID` — and
`ADDisplayModeDescriptionIsSane` re-checks it at runtime, so a future macOS
that moves things produces no modes rather than nonsense ones.

**`CGDisplayPixelsWide` understates virtual displays.** It returns the logical
size even in a 2× mode. `CGDisplayCopyDisplayMode().pixelWidth` is right for
every display type, which also fixed the backing scale this tool reported for
the built-in MacBook panel.

**Mirroring alone does not give you HiDPI.** macOS pairs mirrored displays by
pixel count and picks the virtual display's 1× mode, which has exactly the
same pixel count as the panel. The 2× mode has to be applied by name
afterwards.

**Gamma changes die with the process.** CoreGraphics restores the calibrated
ramp when the process that called `CGSetDisplayTransferByTable` exits, so
`color dim` holds the terminal open and says why. A resident app does not have
this problem.

**`SLSGetDisplayModeMinRefreshRate` takes a `float*`.** Passing a `double*`
does not crash; it writes four bytes into eight and produces a denormal that
reads as a plausible refresh rate.

**DDC silence is not DDC absence.** A monitor that never answers `Get VCP`
usually still obeys `Set VCP`. The first version of this tool probed with a
read and declared anything silent to be DDC-less, which handed a perfectly
controllable display over to gamma dimming. The address cannot be deduced
from which chip produced a null message either: this Mac's display
coprocessor returns the same buffered reply for both `0x37` and `0xB7`.

**A menu-bar app never sees a suspended distributed notification.** An
accessory app is never the active application, and the default suspension
behaviour queues notifications for inactive apps — so the automation hooks
have to register with `.deliverImmediately` or they never fire at all.

## Layout

```
Sources/
  CAwesomeDisplay/        Objective-C declarations for private classes
  AwesomeDisplayCore/
    Support/              dlsym resolver, errors
    PrivateAPI/           SkyLight, DisplayServices, IOAVService, CoreDisplay, OSD
    Displays/             enumeration, modes, arrangement
    EDID/                 parser and reader
    DDC/                  packet layer, service locator, VCP, MCCS
    Brightness/           per-display mechanism selection
    Color/                gamma, Night Shift, framebuffer remap
    Virtual/              virtual displays, HiDPI, override plists
  awesomedisplay/         the CLI
  AwesomeDisplayApp/      the menu-bar app
Scripts/build-app.sh      packages the app into AwesomeDisplay.app
Tests/                    69 tests over the pure logic
```

## Requirements

macOS 14+, Apple Silicon or Intel, Xcode 16+. The app must not be sandboxed:
every feature here needs IOKit service access or the window server's private
interfaces, both of which App Sandbox blocks.

## Safety

- Resolution and mirroring changes use `.forSession`, so a mode that blanks a
  panel is gone after a logout.
- `display off` refuses to disable the only display.
- `hidpi enable` is self-healing: the virtual display belongs to the process,
  so if it dies the mirror collapses on its own.
- Nothing writes to a monitor's EEPROM.
