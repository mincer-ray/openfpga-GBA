# GBA for Analogue Pocket

[![Latest Release](https://img.shields.io/github/v/tag/mincer-ray/openfpga-GBA?label=latest)](https://github.com/mincer-ray/openfpga-GBA/releases/latest) [![Downloads](https://img.shields.io/github/downloads/mincer-ray/openfpga-GBA/total)](https://github.com/mincer-ray/openfpga-GBA/releases) [![Platform](https://img.shields.io/badge/platform-Analogue%20Pocket-blue)](https://openfpga-library.github.io/analogue-pocket/)

From [MiSTer GBA core](https://github.com/MiSTer-devel/GBA_MiSTer) at the `accuracy` branch

## Features

- **Accuracy from MiSTer** - test scores now on par with spiritualized
- **Save States** - v1 core memories can be read by v2 but v2 memories are not compatible with v1 cores
- **Fast Forward + Audio (Bound to Y button)**
- **Button Turbo (Bound to X button)**
- **Cartridge Play** - load a cartridge from the pocket slot with all core features enabled. loading a memory does NOT overwrite cart save. only manual saves update the cart. Sleep/Wake for now does not work on physical carts.
- **Automatic RTC and Rumble** - no more force quirk toggle everything just works
- **Link Cable** - 2/3/4p Multiplayer, GCN link, GBA wireless, Single Pak download
- **Multiboot** - boot a multiboot program from SD with a cart in the slot, the cart save gets backed up first
- **Filters**
- **Color correction** — GBA 2.2, GBA 1.6, NDS 1.6, VBA 1.4

## Accuracy

This is a port of the MiSTer accuracy branch and produces competitive scores in most GBA test suites

## Fast Forward

Fast forward is locked at 2x max speed. You can toggle fast forward button behavior (toggle or hold) in the pocket menu. You also toggle fast forward audio (chipmunk audio) enabled or disabled.

## RTC/Rumble/Romhacks

The core automatically detects RTC and Rumble on any game including romhacks.

## Color Correction

![The same Golden Sun scene with color correction off and with each of the four presets](assets/color-correction.gif)

## RTC and Save Compatibility

NEW (0.8.0 and above): RTC timestamp is now saved as an external .rtc file next to the .sav. This should increase save compatibility with other cores and emulators since the .sav now presents as correctly sized. Downgrade flow is included so on updating to a version of the core with the new feature, the core should correctly update your saves as well.

LEGACY (0.7.1 and below): When a game uses RTC (either detected automatically or forced on), the core appends RTC data to the end of the save file. This makes the save file larger than a standard GBA save. If you then try to load that save on a GBA core that doesn't support RTC, it will fail with an error because the save file size doesn't match what the core expects. To use the save on a non-RTC core, you would need to trim the extra RTC bytes from the end of the file to restore it to its original size.

>For saves you might be having issues with try the new online self help tool I have added here:
>
>https://www.peterdegenaro.com/pages/rtc-save-tool.html

For save files produced by older releases, the following tools might be able to help, but I have not tested them:
- [mGBA](https://mgba.io/) — The built-in Save Converter tool (Tools → Save Converter) can export saves with RTC data stripped. Requires mGBA v0.10.3 or later.
- [save-file-converter](https://github.com/euan-forrester/save-file-converter) — A web-based tool that can convert and resize save files across many retro formats.

## Multiboot

Put a multiboot program at `/Assets/gba/common/multiboot.mb` and turn on **Boot Multiboot File** in the core menu. The setting applies the next time the core is launched. This lets tools like Poke Transporter GB run with a cart in the slot, without a link cable transfer.

Insert the cart before choosing **Play Cartridge**. Every launch backs up the cart save to `/Saves/gba/common/cart-backups/` first. If the backup fails the loading text turns red and the program does not start. If this happens, create the `cart-backups` folder on the SD card and try again.

- **Reset Core** boots normally. Relaunch the core to run the program again.
- Only SRAM and Flash saves can be backed up, EEPROM carts are not supported.

## Installation

The core should be available on pocket manager apps, or you can install manually:

1. Download the latest release
2. Copy the 3 folders `Cores/`, `Platforms/`, `Assets/`  to your SD card
   - **macOS users:** Note: macOS Finder replaces folders instead of merging them so do it all manually and be careful.
3. Place your ROMs and `gba_bios.bin` in `/Assets/gba/common/`

## Known Issues

- **Sleep/Wake does not work on physical carts** 
- **64MB Video carts do not work** you cant watch shrek, shrek 2, or shark tale =(

## Building from Source

Should be very easy

### Prerequisites

- Docker
- `raetro/quartus:21.1` Docker image

### Build

```bash
./scripts/build.sh
```

## Credits

- **[MiSTer GBA core](https://github.com/MiSTer-devel/GBA_MiSTer)** — original FPGA GBA implementation
- **[Analogue openFPGA](https://www.analogue.co/developer)** — platform framework and core template
- **[budude2/openfpga-GBC](https://github.com/budude2/openfpga-GBC)** — reference for MiSTer-to-Pocket porting patterns
- **[agg23](https://github.com/agg23)** — analogue-pocket-utils and reference SNES/NES Pocket cores

## License

GPL-2.0 — see [GBA_MiSTer LICENSE](https://github.com/MiSTer-devel/GBA_MiSTer/blob/master/LICENSE) for details.
