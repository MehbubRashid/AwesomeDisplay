# AwesomeDisplay — free macOS display manager with custom resolutions

**Create virtual displays at any custom resolution, unlock HiDPI on monitors
macOS refuses to scale, and control hardware brightness over DDC/CI — free and
open source, with no Pro tier, no licence key and no trial.**

A free, MIT-licensed alternative to BetterDisplay and MonitorControl for macOS,
built from scratch against Apple's private display APIs. Every feature is in
the free version, because there is no other version.

<p align="center">
  <img src="docs/menu-bar.png" alt="AwesomeDisplay menu bar app for macOS showing brightness sliders, virtual displays and custom resolutions" width="358">
</p>

---

## What it does

- **Virtual displays with any custom resolution.** Type the width and height
  you want — `2560x1080`, `1450x645`, anything. Not a fixed preset list. Each
  one is saved, switchable on and off from the menu bar, and comes back after a
  reboot.
- **HiDPI / Retina scaling on displays macOS won't offer it for.** Plenty of
  1440p and ultrawide monitors can render a crisp 2× desktop; macOS just
  doesn't list the option. One switch turns it on.
- **Hardware brightness over DDC/CI** on external monitors, including the many
  panels that accept commands but never answer them — a case that defeats most
  tools.
- **Hidden resolutions and refresh rates** the window server knows about and
  System Settings never shows.
- **Software dimming below a monitor's own minimum**, via gamma tables, for
  late-night work on a panel that will not go dark enough.
- **Night Shift, True Tone, colour inversion, rotation, underscan, HDR toggle,
  XDR reference presets**, and save/restore of your display arrangement.
- **Lid-closed mode for always-on Macs.** Close the lid and external monitors
  go dark (no signal, so they drop into standby) while a hidden screen keeps a
  desktop alive for remote access -- Jump Desktop, Screen Sharing, automation.
  Open the lid and everything comes back. With no monitor connected it stays
  out of the way, and if the app quits macOS turns the monitor back on itself.
- **A full command-line tool** alongside the menu-bar app, so everything is
  scriptable.

## Why another one

| | AwesomeDisplay | BetterDisplay | MonitorControl |
|---|---|---|---|
| Price | Free, MIT | Free tier + paid Pro | Free, MIT |
| Virtual displays | Yes | Yes | No |
| Custom resolutions | Yes | Yes | No |
| HiDPI on non-HiDPI monitors | Yes | Yes | No |
| DDC brightness | Yes | Yes | Yes |
| Write-only DDC monitors | Yes | Yes | Partly |
| Command-line interface | Yes | Yes | No |
| Open source | Yes | No | Yes |

BetterDisplay is excellent and this project owes it the idea. The difference
here is that AwesomeDisplay has no paid tier at all — no Pro features, no
trial, no licence server — and the source is yours to read and change.

## Install

### Build it yourself (recommended)

Requires macOS 14 or later and Xcode 16+ (for the Swift 6 toolchain).

```bash
git clone https://github.com/MehbubRashid/AwesomeDisplay.git
cd AwesomeDisplay
./Scripts/build-app.sh --install
open -a AwesomeDisplay
```

That builds `AwesomeDisplay.app`, ad-hoc signs it and copies it to
`/Applications`. Look for the sun icon in your menu bar.

Leave off `--install` to build into `./build` without touching
`/Applications`, or add `--debug` for a faster, unoptimised build.

### Command-line tool only

```bash
swift build -c release
./.build/release/awesomedisplay doctor
```

### Starting it at login

System Settings → General → Login Items → add `AwesomeDisplay`.

### Uninstall

Quit from the app's menu, delete `/Applications/AwesomeDisplay.app`, then:

```bash
defaults delete pro.awesomedisplay.shared
defaults delete pro.awesomedisplay.AwesomeDisplay
```

## Using it

Click the sun in the menu bar. Each display gets a brightness slider; the
chevron opens its resolution, rotation and HiDPI switch. **Add display**
creates a virtual display — pick a preset or choose **Custom…** and type any
resolution you like.

### Command line

```bash
awesomedisplay list                      # every display, with identity and scale
awesomedisplay brightness 50 -d external # set brightness, any mechanism
awesomedisplay modes --hidden            # resolutions System Settings hides
awesomedisplay modes set 2560x1440       # switch resolution
awesomedisplay dummy add -r 2560x1080 --name "Ultrawide"   # save a virtual display
awesomedisplay dummy on "Ultrawide"      # switch it on
awesomedisplay hidpi enable -d external  # 2x on a monitor macOS won't scale
awesomedisplay ddc probe                 # what DDC/CI your monitor really does
awesomedisplay edid                      # decode your monitor's EDID
awesomedisplay doctor                    # which private APIs this macOS has
```

Every command takes `--json`, so it scripts cleanly. `--help` on any of them
explains the rest.

## Requirements and limits

- **macOS 14 (Sonoma) or later.** Developed and tested on macOS 26 on Apple
  Silicon.
- **DDC/CI brightness needs Apple Silicon.** It goes through `IOAVService`,
  which is the Apple Silicon path. Intel Macs use a different I²C interface
  that is not implemented here yet. Everything else — virtual displays, HiDPI,
  resolutions, gamma dimming, Night Shift — is architecture-independent.
- **The app must not be sandboxed.** Every feature needs IOKit service access
  or the window server's private interfaces, both of which App Sandbox blocks.
  That is why it is distributed as source rather than through the App Store.
- **Gatekeeper.** The build script signs ad-hoc, which is fine for an app you
  built yourself on your own Mac.

## FAQ

**Why doesn't my external monitor's brightness respond on Apple Silicon?**
Many monitors accept DDC/CI commands but never answer them, so tools that
probe with a read conclude there is no DDC at all and fall back to dimming the
picture in software. AwesomeDisplay treats a silent monitor as write-capable
and drives the real backlight. Run `awesomedisplay ddc probe` to see which
kind yours is.

**Can I set a resolution macOS doesn't offer?**
Yes, two ways. `awesomedisplay modes --hidden` lists resolutions the window
server already knows and System Settings filters out, and you can apply any of
them. For a size your panel genuinely cannot do, create a virtual display at
that resolution instead.

**Does it work on Intel Macs?**
Virtual displays, custom resolutions, HiDPI, gamma dimming and the rest should.
DDC/CI brightness will not — see the limits above.

**Is it really free?**
Yes. MIT licensed, no paid tier, no telemetry, no network access at all.

**Why does HiDPI need a virtual display?**
macOS decides which displays get scaled modes and will not offer them to many
perfectly capable monitors. AwesomeDisplay renders the desktop on a virtual
display at double density and mirrors your real panel onto it, so the panel
scans out a framebuffer that was rendered at 2×. There is also a permanent
route that writes a display override plist — `awesomedisplay hidpi override`.

**Will it survive a macOS update?**
Possibly not. Everything here rests on undocumented APIs. `awesomedisplay
doctor` (or Diagnostics in the app) probes all 38 of them and names the feature
each missing symbol would take with it, so a breakage is diagnosable rather
than mysterious.

## How it works

macOS has no single display-control API, so AwesomeDisplay uses several
private ones: **SkyLight** for hidden display modes, rotation and HDR,
**`CGVirtualDisplay`** for virtual screens, **`IOAVService`** for DDC/CI over
I²C, **DisplayServices** for Apple panels, **CoreDisplay** for identity and
**CoreBrightness** for Night Shift and True Tone.

Private symbols are resolved with `dlsym` rather than linked, so a symbol
Apple removes becomes a feature that reports itself unavailable instead of an
app that will not launch.

[DEVELOPMENT.md](DEVELOPMENT.md) has the architecture, the build order, and
the measured details that are wrong in most places that document them — the
window server's mode struct is 212 bytes, not 260, and so on.

## Contributing

Issues and pull requests welcome, particularly:

- Intel Mac support for DDC/CI (`IOI2CInterface`)
- Media-key interception driving DDC brightness
- Picture-in-picture and screen streaming

```bash
swift test    # 79 tests over the parsing and arithmetic
```

## Licence

MIT — see [LICENSE](LICENSE). Not affiliated with Apple, BetterDisplay or
MonitorControl.

---

<sub>Keywords: macOS display manager, virtual display macOS, custom resolution
macOS, HiDPI macOS, Retina scaling external monitor, DDC/CI brightness Apple
Silicon, dummy display macOS, headless Mac display, BetterDisplay alternative,
MonitorControl alternative, free macOS monitor control, change monitor
brightness Mac, hidden resolutions macOS, macOS display utility open
source.</sub>
