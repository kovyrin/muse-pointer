# Muse Pointer

Control your Mac hands-free with a Muse 2 headband. Turn your head to move a pointer, wink to click,
and wink with the other eye to scroll by nodding.

Muse Pointer is a small menu-bar app written in [Blood](https://blood-lang.org). It talks to the
headband over Bluetooth and needs nothing else: no Muse app, no Python, no recordings on disk.

**It does not read your mind.** The pointer follows the headband's gyroscope. Winks show up on the
forehead electrodes because eye movements and the muscles around the eyes produce much larger
voltages than brain activity. That is exactly why they work as a switch.

## How it works

- **Pointing.** The gyroscope gives head rotation 52 times a second. The app removes the sensor's
  zero offset, integrates yaw and pitch into an angle, and smooths small movements more than fast
  ones. About 31 degrees of head turn spans the screen horizontally and 20 degrees vertically.
  Gravity from the accelerometer keeps pitch from drifting. Nothing can correct yaw, so a quick
  "no" head shake resets the horizontal center.
- **Clicking.** A wink moves the two forehead electrodes (AF7 and AF8) in opposite directions,
  while a normal blink moves them together. The app watches the left-right difference, learns the
  size and direction of your wink from two examples, and rejects pulses that look like blinks, ear
  noise or the other eye. A faint wink still counts when it ends with a larger return pulse.
- **Aiming.** Your head moves a little when you wink. The click goes to the median pointer
  position from 320 to 100 ms before the wink started, and only if the pointer was still.
- **Scrolling.** A wink with the other eye locks the pointer and enters scroll mode. Tilt your head
  up or down from where it was; the further you tilt, the faster the page moves, up to 1,050 pixels
  per second. A 1.5 degree dead zone stops it. Wink the scroll eye again to leave.

## Build

You need macOS 15 or later on Apple silicon, the Xcode command line tools and
[Blood](https://github.com/anomalyco/blood#install) 0.0.30.

```sh
./scripts/build-app.sh
open "build/Muse Pointer.app"
```

The script builds a release binary, wraps it in an app bundle and signs it ad hoc for your Mac.
Run the tests with `blood test src/` from the repository root.

## Use

1. Switch on the Muse 2 and close the Muse app, which would hold the connection.
2. Open Muse Pointer and allow Bluetooth. It connects to the first Muse it finds.
3. Face the center of the main display and keep still for two seconds.
4. Wink twice with the eye you want for clicks, then twice with the other eye for scrolling.
   To skip scrolling, choose **Clicks only** in the menu.
5. Turn your head to move the pointer. Shake your head "no" once to recenter it.

The app starts in **Ghost mode** every time: it draws the pointer and shows each detected wink as a
gold ring, but sends nothing to other apps. Practice there until the winks land where you expect.

### Live clicks and scrolling

1. Choose **Open click test** from the menu to get a big button to aim at.
2. Choose **Enable clicks and scrolling**. macOS asks for permission to control the computer.
   On macOS 27.3 and later, the setting is under Privacy & Security → System & App Protection
   Override; earlier versions list it under Accessibility. Restart the app after you allow it.
3. A red **LIVE** tag follows the pointer while clicks are on.

**Control-Option-G** pauses everything and switches live input off. Losing the signal, even a
single Bluetooth packet, or recalibrating also switches it off. Nothing is sent while the menu is
open or a mouse button or modifier key is held, and a wink that started then never clicks. Clicks
need a fresh wink that started at least 0.6 seconds after you enabled them, and two clicks are at
least 0.8 seconds apart.

A blink or a twitch can still click something you didn't mean to. Keep sensitive windows closed
while you get used to it.

## Try it without a headset

The repository includes a 26-second synthetic session used by the tests. Replay it through the app:

```sh
"build/Muse Pointer.app/Contents/MacOS/MusePointer" --replay tests/fixtures/session.json
```

It calibrates both eyes, clicks, scrolls and recenters, in a loop. Live clicks and scrolling stay off
during a replay.

## Tips

- Wet the forehead sensors a little and check that the band sits snugly behind the ears.
- A charger can add electrical noise. The menu shows whether the Mac runs on battery.
- If the overlay says to check a signal, adjust the named electrode: TP9 and TP10 sit behind the
  ears, AF7 and AF8 on the forehead.

## Layout

| Path | Contents |
| --- | --- |
| `src/*.blood` | Muse packet decoding, head tracking, wink detection, the engine and the click gate |
| `src/mac/` | The menu-bar app: Apple framework bindings, CoreBluetooth link, overlay, clicks and scrolling |
| `src/*_tests.blood` | A frame-by-frame replay test, the lost-packet test and click gate tests |
| `tests/fixtures/session.json` | The scripted session the replay tests and `--replay` use |

## License

MIT. See [LICENSE](LICENSE).
