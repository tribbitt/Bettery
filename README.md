# Bettery

A drop-in replacement for the MacOS menu bar Battery widget. Offers convenience, more features, and customizability, all in one place. 

![macOS 13+](https://img.shields.io/badge/macOS-13%2B-blue) ![Swift](https://img.shields.io/badge/Swift-5.9-orange)

## Features

- **Automatic Energy Mode**: If you're running an intensive app, Bettery assumes that's not the time to save battery. Past a threshold you can set, Bettery turns Low Power Mode on and off for you based on live CPU/GPU load, with a battery-percentage floor so it stays on when you're running low.
- **Instant updates**: The icon changes as soon as you plug in, unplug, or change Low Power Mode. 
- **Menu-bar icon**: Fills like the macOS battery icon, with a color for each state that you can change, plus an optional smiley that frowns when the battery gets low. It turns dark on a light menu bar. 
- **24-hour battery graph**: A small version of the Battery Level graph in System Settings. Each bar shows 30 minutes. Bars and a strip in the Charging color show when the power adapter was connected, Low Power Mode is yellow, and 10% or less is red. 
- **Using Significant Energy**: See the apps that drain your battery, and quit them with one click. 
- **Customization**: Change graph and fill colors (including a Party Mode which makes the widget RGB), font, smiley, and more. 

## Requirements

- macOS 13 Ventura or later
- Apple Silicon Mac (Intel macs may be missing features)

## Installation

### Build from source

You need Xcode 27 or later.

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

Click the battery icon in the menu bar to open the menu. It has the order and the names of the macOS Battery menu, and adds the graph and the options.

**Menu**
- **Battery**: the power source, and how long until the battery is fully charged. If you hide the percentage in the menu bar, it shows here
- 24-hour battery graph
- **Automatic Energy Mode**: turns Low Power Mode on and off for you
- **Low Power Mode**: turn it on or off yourself, for example because you are near a power source. This turns off Automatic Energy Mode
- **Using Significant Energy**: the apps that use the most energy, each with a Quit button
- **Options**: see below
- **Battery Settings…**: opens Battery in System Settings
- **Quit Bettery**

**Options → Thresholds**

You only see these while Automatic Energy Mode is on.

| Group | Setting | Default | What it does |
|---|---|---|---|
| Turn Low Power Mode Off Above | CPU | 85% | Turns Low Power Mode **off** when CPU use rises above this |
| | GPU | 85% | Turns Low Power Mode **off** when GPU use rises above this |
| Turn Low Power Mode On Below | CPU | 75% | Turns Low Power Mode **on** when CPU and GPU use are both below their values |
| | GPU | 75% | See CPU |
| | Battery | 25% | At or below this level, Low Power Mode turns on, whatever the CPU and GPU do |
| | Low Power Mode When Charging | Off | Uses the same rules while the power adapter is connected. Without it, Low Power Mode is off on the adapter |

Leave a gap between the two groups. CPU and GPU use goes up and down a lot, and the gap stops Low Power Mode from changing all the time. 

How switching works:

- Bettery reads the load, the battery level and the power adapter every 5 seconds.
- A high load turns Low Power Mode off at once. It turns on again after 1 minute of low load.
- Plugging in, unplugging and the battery limit count after two readings, so a loose plug does nothing.
- A battery that reaches the limit always turns Low Power Mode on, also if you turned it off before. If you turn it off after that, it stays off. The limit ends 2% above the value.
- On the power adapter, Low Power Mode stays off, also at a low battery level, unless Low Power Mode When Charging is on.
- Bettery switches once for each change. If you change Low Power Mode in Control Center or System Settings, your choice stays until the load, the adapter or the battery limit asks for another state.
- Bettery starts the decision again when you change a threshold or turn Automatic Energy Mode on.
- If more than one user of the Mac is logged in, only the Bettery of the user at the screen switches, with the settings of that user.

How energy is measured: macOS counts the CPU energy of each process. Bettery reads the counters once a minute and shows up to 5 open apps that used 0.5 W or more, on average, over the last 2 to 3 minutes. The helpers inside an app count with it, but an app inside another one, such as Simulator in Xcode, counts by itself while it is open. GPU energy and Safari's web pages, which run outside the Safari app, are not in the number. Intel Macs do not have these counters, so the list stays empty there.

**Options → Appearance**
- **Graph**: a color for each state (Charging, Normal, Low Power Mode, Sleep)
- **Fill**: show or hide the fill of the icon, with a color for each state (Charging, Normal, Low Power Mode, Low Battery)
- **Smiley**: show or hide the smiley, with a face and a color for each state
- **Font**: System or any installed font family
- **Battery Percentage**: show or hide the percentage to the left of the icon
- **Dark Icon**: the icon and the percentage are always black. You do not need it for a light menu bar: there the icon turns dark by itself
- **Blink at Low Battery**: the icon blinks when the battery gets low
- **Restore Default Colors**: also resets the font, Dark Icon, Fill and the smileys

**Party Mode**: The fill goes through all colors, and your icon is RGB! It uses almost no energy. The switch is in the color panel, which you open with a color in Appearance > Fill. Party Mode and the blink stay off while Reduce Motion is on in System Settings.

**Other options**
- **Launch at Login**: Duh
- **Notifications**: tells you when Automatic Energy Mode turns Low Power Mode on or off, and warns you if it changes often
- **Restore Default Settings**: reset all settings in Bettery, except Launch at Login

## To avoid Bettery asking for your password every time it changes Low Power Mode:

Click **Allow Changes Without a Password…** in the menu, below Low Power Mode. It installs a sudo rule, so Bettery can change Low Power Mode without asking you. You only need this once, and the row goes away after it. The rule is for your account only: every other user of the Mac clicks it once too. A user who is not an administrator needs the name and password of one.

To remove it later:
```sh
sudo sh -c 'cd /etc/sudoers.d && rm -f bettery-low-power-* bettery-pmset betterysaver-pmset'
```

This removes the rules of all users. The rule is in `/etc/sudoers.d/bettery-low-power-`, followed by your user ID, and allows two commands: `pmset -a lowpowermode 0` and `pmset -a lowpowermode 1`. The other two files are from earlier versions and allowed every `pmset` command. If you have one of them, **Allow Changes Without a Password…** shows again, and the new rule replaces them. If they belonged to another user, that user sees the row at the next opening of the menu.

Without the rule, Bettery asks for your password when you use the Low Power Mode switch. Automatic Energy Mode never asks, so it cannot switch.

## Tests

```sh
swift test
```

The tests open no window and do not use your history or settings.

## Data storage

Battery history (that is shown in the 24-hour graph) is stored at:
```
~/Library/Application Support/Bettery/history.json
```

Deleting `Bettery.app` won't delete this file. Delete it manually if you uninstall, but it should be a pretty small file as it's capped at 24 hours of battery info. 
