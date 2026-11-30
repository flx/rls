# RLS — randomized light schedules for HomeKit

A small SwiftUI app (Mac Catalyst + iPhone) that writes day-to-day randomized
on/off automations for a HomeKit outlet. Your home hub (Apple TV / HomePod)
runs the automations, so the app only needs to run when you create or re-roll
a schedule.

## Status

- [x] Project scaffold (Mac Catalyst + iOS, HomeKit entitlement, usage string)
- [x] List homes, hub state, and outlet/switch services with a PowerState characteristic; pick one
- [ ] Manual on/off toggle
- [ ] Create / re-roll the randomized weekly schedule
- [ ] List of the triggers the app created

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
