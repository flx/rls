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
xcodegen generate
open RLS.xcodeproj
```

In Xcode, open Signing & Capabilities and choose your team. HomeKit on Mac
Catalyst requires **development** signing because Developer ID profiles don't
support it. Run the "My Mac (Mac Catalyst)" destination or an iPhone.

## License

GPL-3.0. See [LICENSE](LICENSE).
