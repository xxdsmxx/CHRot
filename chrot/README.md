# CHRot Lite

**Version 2.0-beta**

CHRot Lite is a Complete Heal (CH) rotation manager for EverQuest multiboxers. It lets you organize your clerics, choose who they heal and control the timing of their casts, all from one window. It works across multiple computers connected through DanNet.

The idea is simple: you manage the fight, and CHRot helps coordinate the heals.

## What you can do

- Run a configurable CH rotation with your clerics.
- Discover clerics, load them and assign them to the rotation.
- Add or remove clerics while the rotation is running.
- Switch heal targets, adjust cast spacing and change HP cancellation settings on the fly.
- Set fallback targets and arrange your clerics in casting order.
- See who's casting, who's next, mana levels and casting status.
- Watch mana trends to find a sustainable healing pace.
- Save your lineup and settings for next time.

## Getting started

You'll need MacroQuest with Lua and ImGui, MQ2DanNet on your manager and clerics, and MQ2Cast on each cleric. Make sure each cleric has Complete Heal memorized.

Choose a separate character to run the manager. Use one manager for your clerics and turn off any other automated healing or casting scripts on them to avoid conflicts.

1. If you're upgrading, stop and unload any existing CHRot scripts and back up your folder and settings.
2. Extract the ZIP into your MacroQuest `lua` directory so you have `MacroQuest/lua/chrot/init.lua`.
3. If you use multiple computers, install the same version on each one. CHRot doesn't copy or download files to other computers.
4. If needed, load the plugins with `/plugin MQ2DanNet` and, on your clerics, `/plugin MQ2Cast`.
5. On your manager character, type /lua run chrot into the MQ window.

The window opens with the rotation stopped. CHRot is designed for attended play with your own authorized characters on the same server and trusted DanNet network. Stay at your keyboard, follow your game and server rules, and stop the rotation before stepping away.

## Your first rotation

1. CHRot discovers available clerics at startup. Click **Discover Clerics** to refresh the list whenever needed.
2. Click **Load All**, or use the individual Load buttons, and wait for your clerics to report.
3. Under **Unassigned Clerics**, click **Assign** next to the clerics you want. Use Up and Down to arrange them before starting.
4. Open **Rotation settings**, enter your tank's name in **Heal target**, and click **Apply target**. For optional fallback targets, enter names separated by spaces and click **Apply fallbacks**.
5. Set **Cast spacing** (4.5 seconds by default).
6. Once everyone is ready, click **Start Rotation**.

If a cleric hasn't been discovered because they're out of zone, you can load the worker manually on that character using `/lua run chrot worker ManagerName`. Replace `ManagerName` with your actual manager's character name. Once the worker reports, it can appear under Unassigned Clerics.

## Finding the right cast spacing

Cast spacing is the time between the start of one cleric's heal and the start of the next. It isn't the length of the Complete Heal cast itself.

With a 10-second CH, give each cleric enough time to finish casting and recover before their next turn. The manager shows the estimated rotation cycle and warns when it's under 12 seconds.

| Clerics | Example spacing | Full cycle |
| --- | --- | --- |
| 1 | 14.0 s | 14.0 s |
| 3 | 4.5 s | 13.5 s |
| 4 | 4.0 s | 16.0 s |
| 5 | 3.0 s | 15.0 s |

These are starting points, not guaranteed timings. Latency, mana, spell recovery and combat conditions can affect casting. Try your settings somewhere safe before relying on them in a fight.

### Watch your mana

After collecting enough samples, CHRot shows whether each cleric is gaining, draining or holding steady, along with a rough percentage change per minute. You'll also see an overall mana trend and an estimated time until the first cleric runs out of mana, when applicable.

If your clerics are consistently draining, try increasing the cast spacing and watch what happens. Mana trends are estimates, and CHRot won't automatically change your timing.

### Cancel CH at high HP

Want to save mana on heals that aren't needed? Enable **Cancel CH at high HP** and set **Cancel HP %** (90% by default). During the final second of the cast, CHRot checks the heal target once and tries to cancel if their HP is at or above your threshold.

This is off by default. When it's off, CHRot won't cancel a heal based on HP.

## While the rotation is running

**Current Caster** (green) shows whose turn it is, and **Next Caster** (blue) shows who's next in the lineup. Several clerics may still be casting at once.

You can use **Apply target** to switch future heals to another tank, change the cast spacing, or use **Unassign** and **Assign** to adjust the cleric lineup. Wait for each transfer to finish before making another change.

If a cleric can't cast, the rotation can skip them. If a handoff is lost or rotation ownership becomes uncertain, CHRot may stop instead of risking duplicate casts.

If some clerics aren't ready when you start, **Start Available Clerics** lets you proceed with the ready ones and moves the others to Unassigned. This changes your saved lineup; regular Start Rotation doesn't.

## Stopping and closing

| Control | What it does |
| --- | --- |
| Stop Rotation | Stops new heals and keeps the workers loaded for another start. |
| Unload All | Stops the rotation if needed and unloads reporting workers, leaving the manager open. |
| Exit CHRot or X | Stops the rotation, waits for active casts and known workers (including unassigned clerics) to finish and exit, saves settings and closes the application. |

When you reopen CHRot, your target, lineup and settings return, but the rotation is stopped. Click Load All to get the clerics ready again.

If a worker can't confirm that it stopped or exited, the manager stays open during shutdown and reports the issue. Reconnect that box, check `/lua ps` and retry. A missing status doesn't prove that a script is unloaded; verify disconnected or unconfirmed clerics manually, including earlier unsuccessful loads reported in chat.

## Quick troubleshooting

- **Can't find a cleric?** Check DanNet, click Discover Clerics, or manually load their worker if they're out of zone. You can also add locally visible or previously verified clerics by name.
- **Load isn't working?** Make sure the same version is installed on that computer and the required plugins are loaded.
- **Rotation won't start?** Check your applied target, cleric assignments and readiness. The manager identifies workers that don't respond.
- **A cleric is skipping?** Check mana, range, spell gem, movement and combat conditions.
- **Mana trend isn't showing yet?** Give the rotation some time to collect samples.

If a stop is unconfirmed, verify that the workers are idle before starting again or using another manager. Turn on **Debug Mode** for more detailed status information.

## Useful commands

| Command | Description |
| --- | --- |
| `/lua run chrot` | Open the manager. |
| `/lua run chrot worker ManagerName` | Load a cleric manually. |
| `/chrot show` | Show the active manager window. |
| `/chrot stop` | Request a stop on the manager or a worker. |
| `/chrot exit` | Close the manager, or exit an idle and unarmed worker. |
| `/chrot info` | View worker configuration. |
| `/lua ps` or `/lua info chrot` | Inspect running Lua scripts. |
| `/lua stop chrot` | Emergency hard stop only. |

Use the normal Stop or Exit controls whenever possible. A hard stop may leave an already-requested heal in progress. Workers stop scheduling after their manager lease expires if they lose contact; disconnected or frozen clients may need manual attention.

## Saved settings and privacy

Settings are stored locally in the MacroQuest config folder as `CHRot_Lite_<server>_<manager>.lua`. Back up this file to preserve your setup. If the config is invalid, CHRot leaves it untouched; move it aside and restart to restore defaults. Don't edit it while CHRot is running.

CHRot communicates through your existing DanNet network. It doesn't use web services, collect telemetry, download files or send data to its own external server.

## Beta feedback

This build has been tested in-game by its creator and exercised with offline simulations. Independent testing and human code review are still needed before public release. If you find an issue, please include your version, MacroQuest setup, number of clerics and what was happening at the time. Screenshots or relevant MQ logs are helpful!

See [Architecture](ARCHITECTURE.md), [Changelog](CHANGELOG.md), [Testing](TESTING.md) and [Validation](VALIDATION.md) for more details.
