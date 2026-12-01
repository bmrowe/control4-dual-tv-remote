# Dual TV Remote

One Control4 tab, **Watch TVs**, that controls two Samsung TVs in the same room
from a single screen in the Control4 app, including on iPhone.

From that screen you can:

- See each TV's power and the app it is showing, and turn either TV on or off.
- Tap a TV to pick it. The app buttons and the remote then act on that TV.
- Use the remote (arrows, OK, Back, Home, rewind, play/pause). Holding an arrow
  repeats it.
- Set the room volume and mute.
- Turn everything off, after a confirmation.
- In **Settings**, choose the app each TV opens when Watch TVs starts.

## Requirements

Both TVs use the same author's Samsung TV driver
(`tv_ip_Samsung_QN55QN85DAFXZA.c4z`), **version 20261122 or later**: the first
version with the companion remote commands below. That driver is not published
yet; another driver that answers the same commands works too. This driver does
not talk to the TVs itself; it sends commands to the two TV drivers.

## Samsung driver commands

The Dual TV Remote and the Samsung driver talk through hidden commands, sent
with `C4:SendToDevice` to the Samsung driver's device (the proxy each **Left
TV** / **Right TV** property points at resolves to it). Changing any of them
means changing both drivers.

Sent to the Samsung driver:

| Command              | Parameters                                                   |
| -------------------- | ------------------------------------------------------------ |
| `REMOTE_SUBSCRIBE`   | `DEVICE_ID`: this driver's device, which then gets state     |
| `REMOTE_UNSUBSCRIBE` | `DEVICE_ID`                                                  |
| `REMOTE_KEY`         | `KEY`: a TV proxy command name; `ACTION`: press/hold/release |
| `REMOTE_LAUNCH`      | `APP`: home-screen app name; `LABEL`: name to report back    |
| `REMOTE_POWER`       | `STATE`: `on` or `off`                                       |
| `REMOTE_GET_APPS`    | `DEVICE_ID`: where to send the answer                        |

Sent back by the Samsung driver, always from a timer rather than from inside the
caller's `SendToDevice`:

| Command         | Parameters                                                   |
| --------------- | ------------------------------------------------------------ |
| `SAMSUNG_STATE` | `DEVICE_ID`, `POWER` (`on`/`off`), `APP` (last app opened)   |
| `SAMSUNG_APPS`  | `DEVICE_ID`, `APPS`: home-screen app names separated by `\|` |

`SAMSUNG_STATE` goes to every subscriber whenever the TV's power or current app
changes, and once right after `REMOTE_SUBSCRIBE`.

## Setup

1. Add **Dual TV Remote** to the room with the TVs.
1. Set **Left TV** and **Right TV** to the two Samsung drivers. Rename them with
   **Left TV Name** and **Right TV Name** if you like.
1. Set **Audio From** to the TV whose audio reaches the room's speakers.
1. Turn both TVs on and run **Scan TV Apps**. It reads each TV's home-screen
   apps and fills the **App 1** to **App 8** and default-app lists with them.
1. Pick an app for each of **App 1** to **App 8**. These are the app buttons on
   the screen, in order; leave a slot at None to skip it.
1. Refresh Navigators. **Watch TVs** shows up in the room.

An app on only one TV is dimmed while the other TV is selected.

## What Watch TVs does

1. With **Select Room Source** set to Yes, the room selects the **Audio From**
   TV as its video source, so the room turns on and its audio path and volume
   work as usual.
1. Both TVs turn on. A few seconds later both are told to turn on again, since
   switching the room's source can turn off the TV that was the source before.
1. Each TV that was off opens its default app, if one is set.

Opening an app or turning a TV on from the screen also selects the **Audio
From** TV in the room again when the room has lost it (after **All off**, or
after watching something else), so the sound comes back with the picture.

The **Watch TVs** action and programming command do the same.

## Properties

| Property             | Meaning                                                          |
| -------------------- | ---------------------------------------------------------------- |
| Left TV / Right TV   | The Samsung driver for each side                                 |
| Left / Right TV Name | Names shown on the screen                                        |
| Audio From           | The TV wired to the room audio; selected as the room source      |
| Select Room Source   | Yes: Watch TVs selects the Audio From TV in the room             |
| App 1 to App 8       | The app buttons, from the apps found by Scan TV Apps             |
| Left / Right Default | App each TV opens when Watch TVs starts (also set from Settings) |

## Actions

- **Watch TVs** and **All Off**.
- **Scan TV Apps**: reads both TVs' home-screen apps, refreshes the app
  dropdowns, and prints each TV's list. Run it again after installing an app. A
  TV that is off answers with the list from its last scan.

## Programming commands

- **WATCH_TVS**, **ALL_OFF**
- **LAUNCH_APP**: open a scanned app on the Left, Right, or Both TVs.
