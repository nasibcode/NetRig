# 2026-08-25 — Sample app Try / Guides / Traffic

## Context

The iOS sample was a single list of jargon “labs” (whitelist, configurable request, fragments). Newcomers had no obvious place to send a call or see what should happen.

## Tried

- Keep one dashboard list with longer subtitles — still a wall of SDK terms.
- Tab sandbox: **Try it** (transport + canned/custom requests), **Guides** (same behaviors, grouped, with why / you should see), **Traffic** (`InMemoryEventLog`).

## Outcome

Kept the three-tab layout. Guide pinning/retry/auth still inject a one-off `Transport` or pinning mode without leaving the Try it mock toggle stuck. Duplicate `Resources/` folder was left out of the target (still rejected; SampleData only).

## Files

- `SampleApp/NetRigSample/*.swift`, `project.pbxproj`
- `docs/DEVELOPER.md`, `README.md`
