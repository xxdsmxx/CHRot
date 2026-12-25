# CHRot Lite — Changelog

## v2.0-beta — Review release

- Renamed the tested v1.1.6-beta review package to v2.0-beta for the next release milestone.
- No changes to healing behavior, interface controls, saved settings or DanNet communication.

## v1.1.6-beta — Application shutdown

- Closing the window with X now works just like Exit CHRot: stop the rotation, unload known workers (including unassigned clerics), save settings and close the manager.
- The manager stays open and reports the issue if a stop or worker exit cannot be confirmed. Active heals may finish before unloading.
- Stop Rotation still leaves workers loaded so you can start again without reloading.
- Casting, timing, mana analytics and live settings remain unchanged.

## v1.1.5-beta — Interface improvements

- Simplified button names, cleric status messages and rotation controls.
- Kept green Current and blue Next caster indicators, with more concise cleric rows.
- Kept detailed status information available through Debug Mode.
- Expanded timing tests to cover the full rotation, including the handoff from the last cleric to the first.

## v1.1.4-beta — Manual rotation control

- Removed the periodic attendance countdown and confirmation button.
- Start and Stop remain manual; the player must remain present and stop before stepping away.
- Retained worker connectivity leases, zone checks and protection against duplicate or uncertain handoffs. No automatic restart was added.

## v1.1.3-beta — Startup improvements

- Simplified the startup sequence to address configuration acknowledgement timeouts.
- Added bounded retries for clerics that haven't confirmed readiness, with clearer waiting and timeout messages.
- Added Start Available Clerics as an explicit option to start with ready workers and move unavailable members to Unassigned.

## v1.1.2-alpha — Cleric discovery and visibility

- Limited discovery and new assignments to verified clerics.
- Added Current Caster and Next Caster indicators in green and blue, including support for a single-cleric lineup.
- Improved initial window sizing, startup progress and management controls.
- Updated discovery to retain saved assignments when clerics are temporarily unavailable.

## v1.1.1-alpha — DanNet compatibility

- Fixed startup when the DanNet node name is unavailable or does not match the local character.
- Added same-server character routing as a fallback for worker loading and rotation messages.

## v1.1.0-alpha — Initial development build

- Added a single configurable Complete Heal rotation, with one manager and cleric workers coordinated through DanNet.
- Included manual cast spacing, primary and fallback targets, live roster changes, optional final-second HP cancellation and meditation between casts.
- Included cleric discovery, individual and group worker load/unload, mana analytics and saved settings.
- Added cast prerequisite checks, bounded retries, worker connectivity leases and confirmed stop behavior.
- Separated UI rendering from game queries and queued actions.
- Packaged CHRot in the standard chrot/init.lua structure, with startup always stopped.

## Release status

v2.0-beta is the current test build, with the same functionality as v1.1.6-beta. The creator confirmed that the rotation and X shutdown worked in-game on v1.1.6-beta. Offline regression tests have also been run; independent-user testing, code review and remaining in-game validation are still required before public release. See [VALIDATION.md](VALIDATION.md) and [TESTING.md](TESTING.md) for details.
