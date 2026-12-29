# Bettery

A drop-in replacement for the MacOS menu bar Battery widget. Offers convenience, more features, and customizability, all in one place. 

![macOS 13+](https://img.shields.io/badge/macOS-13%2B-blue) ![Swift](https://img.shields.io/badge/Swift-5.9-orange)

## Features

- **Automatic Energy Mode**: If you're running an intensive app, Bettery assumes that's not the time to save battery. Past a threshold you can set, Bettery toggles Low-Power Mode on/off for you based on live CPU/GPU load, with a battery-percentage floor so it stays on when you're running low.
- **Instant updates**: The icon changes as soon as you plug in, unplug, or change Low-Power Mode. 
- **Menu-bar icon**: Fills like the native battery icon with state-aware (customizable!) colors, plus an optional smiley that frowns when battery gets low. 
- **24-hour battery graph**: A small version of the Battery Level graph in System Settings. Each bar shows 30 minutes. Low-Power Mode is yellow, and 10% or less is red. 
- **Significant-energy apps**: See and kill apps that are draining your battery with one click. 
- **Customization**: Change graph and fill colors (including a Party Mode which makes the widget RGB), font, smiley face, light/dark overlay, and more. 

## Requirements

- macOS 13 Ventura or later
- Apple Silicon Mac (Intel macs may be missing features)

## Installation

### Build from source

```sh
git clone https://github.com/your-username/Bettery
cd Bettery
./build_app.sh
```

`Bettery.app` should pop up in the project root. For a universal (arm64 + x86_64) binary:

```sh
./build_app.sh --universal
```

Move `Bettery.app` to `/Applications` and launch it.

## Usage

Click the battery icon in the menu bar to see options.

**Main panel**
- Scrolling 24-hour battery graph
- Check current power source
- See and kill apps using significant energy
- **Automatic Energy Mode**: auto-toggles Low-Power mode
- **Low-Power Mode**: maybe you need low power mode on, even with a demanding task, or are near a power source and can afford leaving it off. Control low-power mode manually. Turning this on disables Automatic Energy Mode. 

**Options → Toggle Thresholds**

These settings are only visible when Automatic Energy Mode is on

| Setting | Default | What is this |
|---|---|---|
| Low-Power Off at CPU | 85% | Turn Low-Power Mode **off** when CPU rises above this |
| Low-Power Off at GPU | 85% | Turn Low-Power Mode **off** when GPU rises above this |
| Low-Power On at CPU  | 75% | Turn Low-Power Mode **on** when CPU drops below this |
| Low-Power On at GPU  | 75% | Turn Low-Power Mode **on** when GPU drops below this |
| Low-Power On at Battery | 25% | Below this battery level, Low-Power Mode stays on regardless of CPU/GPU |
| Low-Power On When Charging | Off | Keep Low-Power Mode active even when plugged in |

You should probably leave a gap between toggle-on and toggle-off thresholds. CPU/GPU usage can be spike-y or unstable, and the gap prevents rapid toggling on/off. 

There is a debounce for auto-toggling, but this is not accessible via settings (yet).

**Options → Appearance**
- **Graph tab**: Color per state (Charging, Normal, Low-Power Mode, Sleep)
- **Fill tab**: Battery icon smiley and fill color per state (Charging, Normal, Low-Power Mode, Low-Battery), plus an Enable Fill toggle
- **Font**: System or any installed font family
- **Battery Percentage**: Show/hide battery percent to the left of the icon
- **Smiley**: Show/hide the smiley overlay. 
- **Dark Icon**: Icon and text are black. For if your menu bar is white of you have a light background.
- **Warning Blink at Low Battery**: Flash the icon when you cross into low battery/

**Party Mode**: Fill color cycles through chroma, and your icon is RGB! Should not have much meaningful performance impact. This setting is in the color-picker window in Appearance > Fill. 

**Other options**
- **Launch at Login**: Duh
- **Notifications**: Tells you when it Auto-Toggles Low-Power Mode, plus a warning if the policy starts rapidly toggling
- **Open System Battery Settings**: shortcut to macOS Battery preferences
- **Restore Default Settings**: reset all settings in Bettery

## To avoid Bettery asking for perms every time it tries to toggle your Energy Mode:

When first launched, there should be a highlighted banner at the top of the drop-down which lets you install a sudoers rule so Bettery can toggle Low Power Mode without asking you every time. This is a one-time thing. 

To remove it later:
```sh
sudo rm /etc/sudoers.d/bettery-pmset
```

## Data storage

Battery history (that is shown in the 24-hour graph) is stored at:
```
~/Library/Application Support/Bettery/history.json
```

Deleting `Bettery.app` won't delete this file. Delete it manually if you uninstall, but it should be a pretty small file as it's capped at 24 hours of battery info. 
