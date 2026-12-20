# RLS - Random Light Switch

Make an empty home look lived-in. RLS switches a lamp on and off at slightly
different times every day, using HomeKit automations that your home hub runs.

You set rough times like "on around 18:00, off around 21:00", and RLS turns
them into a week of HomeKit automations. Each one fires at a random whole minute
inside a window you choose, so "off at 9pm" becomes 20:57 on Monday, 21:11 on
Tuesday, and so on. Press **Re-roll** whenever you want a fresh set of times.

## Features

- Pick any HomeKit outlet or switch (for example one socket of a smart power strip) and switch it on or off by hand.
- Several time slots per outlet, each with its own weekdays. A slot may run past midnight.
- Adjustable random window (default: 5 minutes early to 15 minutes late).
- Each outlet keeps its own schedule. Re-rolling one doesn't touch the others.
- Warnings for slots that overlap or are shorter than the random window.

## How it works

RLS writes ordinary HomeKit automations into your home. Your home hub (an Apple
TV or HomePod) runs them, so your Mac or iPhone can be off. The app only needs
to run when you create or re-roll a schedule.

For each weekday, RLS creates at most two `HMEventTrigger`s per outlet, one for
on and one for off (named e.g. "RLS <outlet> · On Mon"). Each holds one
`HMCalendarEvent` (hour and minute) per slot that fires that day, and a
single-weekday recurrence. So an outlet needs at most 14 automations however
many slots it has. HomeKit limits how many automations a home can hold
(error 49, "Reached maximum limit of objects"); older versions made one per
slot and day, and re-rolling an outlet replaces those. The times are wall-clock, so daylight saving time
doesn't shift them. Two action sets per outlet ("RLS <outlet> · On" and
"· Off") do the actual switching, and the Home app shows them as scenes.
Everything RLS creates is named `RLS …`. On re-roll it deletes only its own
items for the selected outlet, matched by the outlet's HomeKit ID.

## Requirements

- A HomeKit home with a home hub (Apple TV or HomePod).
- A HomeKit outlet or switch with an on/off power control.
- Xcode 27 or later, [XcodeGen](https://github.com/yonaskolb/XcodeGen), and an
  Apple Developer account. Runs on macOS through Mac Catalyst, and on iPhone and
  iPad running iOS 17 or later.

## Build

```sh
brew install xcodegen      # once
cp Config/Local.xcconfig.example Config/Local.xcconfig   # then set DEVELOPMENT_TEAM
xcodegen generate
open RLS.xcodeproj
```

HomeKit on Mac Catalyst needs **development** signing, because Developer ID
profiles don't support it. Your Mac must also be registered as a device in
your developer account. Let Xcode register it on first run, or run:

```sh
xcodebuild -scheme RLS -destination 'platform=macOS,variant=Mac Catalyst' \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration build
```

## Install

```sh
Tools/install.sh
```

This builds an optimized Release copy and installs it as `/Applications/RLS.app`.
HomeKit apps on the Mac can't be signed with Developer ID; outside the Mac App
Store only development signing works. So the app runs only on your registered
Mac, and only until your development certificate or provisioning profile
expires (about a year). The script prints both dates; re-run it to renew.
Your automations live in HomeKit and keep running on the home hub regardless.

## Tests

The scheduling logic has unit tests that run on the iOS Simulator:

```sh
xcodebuild -scheme RLS -destination 'platform=iOS Simulator,name=iPhone 17 Pro' test
```

The app icon is drawn by `Tools/draw_icon.py`.

## License

GPL-3.0. See [LICENSE](LICENSE).
