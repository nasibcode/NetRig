# 2026-08-25 — Sample app missing bundle ID

## Context

Launching `NetRigSample` on the simulator failed with “Simulator device failed to install the application. Missing bundle ID.”

## Tried

- `GENERATE_INFOPLIST_FILE = YES` without a real Info.plist (Xcode emitted an empty plist)
- Copying a folder named `Resources` into the app target (collides with the bundle resource root)

## Kept

- Explicit `SampleApp/NetRigSample/Info.plist` with `CFBundleIdentifier = $(PRODUCT_BUNDLE_IDENTIFIER)`
- `PRODUCT_BUNDLE_IDENTIFIER = com.netrig.sample`
- Demo files under `SampleApp/NetRigSample/SampleData/`

## Outcome

Built app Info.plist contains `CFBundleIdentifier` = `com.netrig.sample`. Clean build and delete the old simulator install if the error persists.
