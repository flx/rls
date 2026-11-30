# RLS — randomized light schedules for HomeKit

A small SwiftUI app (Mac Catalyst + iPhone) that writes day-to-day randomized
on/off automations for a HomeKit outlet. Your home hub (Apple TV / HomePod)
runs the automations, so the app only needs to run when you create or re-roll
a schedule.

## Status

- [x] Project scaffold (Mac Catalyst + iOS, HomeKit entitlement, usage string)
- [x] List homes, hub state, and outlet/switch services with a PowerState characteristic; pick one
- [x] Manual on/off toggle
- [x] Create / re-roll the randomized weekly schedule
- [x] List of the automations the app created

## How the schedule is stored

Each outlet has one or more time slots (on/off pairs; a slot may run past midnight).
Re-roll writes 14 `HMEventTrigger`s per slot, one on and one off for each weekday. Each has an
`HMCalendarEvent` (hour:minute) and a single-weekday recurrence, which should be the same kind
of time-of-day automation the Home app creates (unverified). The times are wall-clock, so DST
doesn't shift them. Apple deprecated `HMTimerTrigger`'s time zone in favour of this.
Two action sets ("RLS <outlet> On/Off") hold the power writes; the Home app is expected
to show these as scenes.

Items named `RLS …` are owned by the app. Re-roll for an outlet deletes only the owned
items whose action writes that outlet's power state, so each outlet keeps its own schedule.
A full week repeats every week until you re-roll.

## Build

```sh
brew install xcodegen      # once
cp Config/Local.xcconfig.example Config/Local.xcconfig   # then set DEVELOPMENT_TEAM
xcodegen generate
open RLS.xcodeproj
```

HomeKit on Mac Catalyst requires **development** signing because Developer ID
profiles don't support it. Your Mac must be registered as a device in your
developer account. On first run, let Xcode register it, or run:

```sh
xcodebuild -scheme RLS -destination 'platform=macOS,variant=Mac Catalyst' \
  -allowProvisioningUpdates -allowProvisioningDeviceRegistration build
```

## License

GPL-3.0. See [LICENSE](LICENSE).
