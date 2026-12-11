# LiveMonitor

An iPad app that turns an iPad into a field monitor for a camera. It takes the camera's HDMI output through a USB-C capture card and shows it full-screen, with LUTs and exposure tools. It was built for a Sony a7 III and an iPad mini (A17 Pro), and should work with any camera and any UVC capture card.

Requires iPadOS 17 or later, which added support for USB (UVC) cameras.

## Features

- **Live feed** from a USB capture card, drawn on the GPU as each frame arrives. The app reconnects on its own when the card is unplugged and plugged back in. It picks the best video format automatically, and the gear menu lets you choose another.
- **LUTs:** import `.cube` files from the Files app. Supports 3D LUTs up to 128³, 1D LUTs and `DOMAIN_MIN`/`DOMAIN_MAX`. A slider blends between the graded and the log picture.
- **False colour** with a legend: crushed blacks, 18% grey, skin, near clip and clipped.
- **Zebras** at 70, 80, 90, 95 or 100%.
- **Focus peaking** with low, medium or high sensitivity.
- **Guides:** frame guides (2.39:1, 1.85:1, 4:3, 1:1, 4:5, 9:16) with a dimmed or black area outside the frame, a rule-of-thirds grid, safe areas (93% / 90%) and a centre mark.
- A status readout showing the capture card's name, the resolution and the measured frame rate. The iPad won't auto-lock while the app is open.

Tap the picture to show or hide the controls.

## Running it

The project is a Swift Playgrounds app package (`LiveMonitor.swiftpm`), so there's no `.xcodeproj`.

**Xcode (Mac):** open `LiveMonitor.swiftpm`. Under Signing & Capabilities, set your own team and bundle identifier. Connect the iPad, turn on Developer Mode on it (Settings → Privacy & Security), and press Run. With a free Apple ID, the app has to be reinstalled every 7 days.

**Swift Playgrounds (iPad):** copy `LiveMonitor.swiftpm` to the iPad and open it in Swift Playgrounds.

## How LUTs and the exposure tools work

Core Image runs with colour management turned off, so the LUT is applied to the camera's signal values exactly as they arrive (S-Log3 code values, for example). This is the same way Resolve or a hardware monitor applies a LUT.

False colour, zebras and peaking run in a Metal shader after the LUT, so they measure the picture you see on screen. Brightness is Rec.709 luma, where 0% is video black and 100% is video white. Keep a Log → 709 LUT on while exposing; on the raw log picture, the false-colour bands don't mean what the legend says.

## Sony a7 III setup

- Turn **HDMI Info. Display** off to get a clean feed without the camera's overlays.
- Set the HDMI output to 1080p if your capture card can't take 4K.
- Sony's free S-Log3 LUTs are in the [Sony Look Profile](https://www.sony.com/electronics/support/software/00263050) download. Use the `SGamut3Cine` files with PP8 and the `SGamut3` files with PP9. `LC-709TypeA` is the softer, ARRI-like look; `LC-709` has more contrast.
