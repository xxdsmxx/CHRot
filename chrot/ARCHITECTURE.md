# CHRot Lite — Architecture

Version 2.0-beta

This document describes how CHRot Lite works, why the main design decisions were made, and where to look in the Lua source when reviewing or maintaining it. It describes the current implementation, not a proposed future system. The release is still a beta; see [VALIDATION.md](VALIDATION.md) for test evidence, development provenance and outstanding review requirements.

## 1. Design goals

CHRot Lite coordinates one Complete Heal rotation for an operator actively playing EverQuest. The player specifies the heal target, cleric order, cast spacing and optional HP cancellation. The script coordinates the turns rather than deciding how fast the player ought to heal.

The main design priorities are:

- Keep the casting and timing logic on the clerics that perform the heals.
- Maintain one clear owner of rotation order and handoffs.
- Validate cast prerequisites instead of repeatedly issuing casting commands.
- Avoid unnecessary game queries, network messages and UI work.
- Stop safely if a handoff or membership change becomes uncertain.
- Require an explicit start, and restore settings without resuming a previous rotation.

## 2. Manager and worker roles

The entire runtime lives in chrot/init.lua. It has two modes, selected by its startup arguments. Each EverQuest client runs its own Lua instance.

| Role | Responsibility |
| --- | --- |
| Manager | Owns the lineup, rotation settings, current turn, handoff sequence, status cache, configuration and ImGui window. |
| Worker | Runs on a cleric. Validates local game state, uses MQ2Cast to cast CH, handles its spacing timer and optional final-second HP check, and sends status and handoff messages. |
| MQ2DanNet | Transports addressed commands and status between the manager and workers, including across computers. |
| MQ2Cast | Executes the worker's local, gem-specific Complete Heal request. |

The manager controls **who goes next**, while each worker controls **whether and when its own cast can start**. The manager does not itself cast Complete Heal on behalf of the clerics, and workers do not directly start their successors. The manager must remain running for handoffs to continue.

This arrangement avoids sharing game state files or requiring synchronized clocks across machines. There is no fixed roster cap in the code, but large rosters still need real-game performance testing. One worker is associated with the manager supplied when it is loaded; the intended deployment is one manager for the participating clerics.

## 3. Discovery and loading

When the manager starts, or the player clicks Discover Clerics, `discover` reads DanNet's peer list and checks locally visible characters' classes. Verified clerics enter the known pool; the Unassigned list is the part of that pool not in the active lineup. A legitimate cleric worker report can also identify an out-of-zone cleric. Newly discovered non-clerics are not added. A worker started on a non-cleric exits before casting.

Discovery is not a continuous scan and does not automatically load scripts. The player explicitly requests Load or Load All; `requestWorker` sends an addressed Lua startup command to the selected character. That client must already have the script and required plugins installed. `processLifecycle` tracks the acknowledgement through worker status or exit reports. A previously saved, temporarily unavailable member can remain in the lineup; Start requires fresh readiness reports.

A discovered peer is not necessarily a running worker. A missing status means Not Reporting, not proof that the Lua has been unloaded. An explicit worker load that doesn't report within 12 seconds is marked unconfirmed.

## 4. Communication and rotation ownership

DanNet messages carry the internal CHRot namespace (lite110), manager name, command type and validated arguments. The sender uses a qualified server_character address when the local DanNet node provides one. Otherwise it uses same-server character routing, with server identity obtained from the game/MQ TLOs. If a reliable local server identity is not available, the script stops at startup. Differing qualified peer prefixes can still affect discovery.

The namespace filters accidental cross-talk; it is not authentication or version negotiation. Install identical code on all participating clients and use only trusted DanNet peers.

Three identifiers protect the normal handoff flow:

| Identifier | Purpose |
| --- | --- |
| Epoch | Identifies one particular run of the rotation. A new Start creates a new epoch. |
| Sequence | Increments for each turn. A worker rejects a stale or duplicate sequence, a wrong epoch, or a new token while it already holds one. |
| Halt nonce | Identifies a particular stop or removal request so an old idle report cannot confirm a new stop. |

A token is permission for one worker to attempt its next CH. It is not a game object or a guarantee that the heal will land. The manager tracks one logical token holder; a worker's in-progress spell may continue after it returns the token. Overlapping CH casts are intentional.

### Starting the rotation

`start` checks the manager's zone, target name, roster and recent worker readiness. The regular Start requires all assigned workers to be ready. Start Available Clerics explicitly removes unavailable members to Unassigned and saves that roster change.

The manager creates an epoch and sends a combined `prepare` message with the settings and recipient. Each worker validates that configuration, arms itself, and reports its epoch and status. `tickRotation` waits for all selected workers to report armed before `dispatch` sends the first token. Only missing workers receive retries, up to three total attempts within eight seconds, spaced 2.5 seconds apart. Duplicate prepare messages for a running matching epoch re-report status without resetting casting state. A failed startup enters the normal stop path.

### A normal handoff

1. The manager dispatches a token to a fresh, armed worker.
2. The worker checks its cast prerequisites and requests CH locally.
3. The worker confirms that CH actually began, then starts its spacing timer.
4. When the chosen interval elapses, the worker returns a `yield` message with its epoch, sequence and failure count.
5. The manager verifies the current holder, epoch and sequence, then dispatches the next eligible roster member.

The next cleric may be on a different computer. Cast timing is a goal measured from locally confirmed cast start; network latency, spell recovery, failed attempts and client scheduling can add delay. There is no automatic cadence adjustment.

## 5. Local casting and HP cancellation

The worker state machine has three turn phases: prepare, confirm and spacing. The `pulse` function advances these phases; an independent cast watcher can remain active after a turn is handed back.

- **Prepare:** `validateCast` checks character state, other casting activity, Complete Heal's memorized gem, MQ2Cast readiness, a valid heal target, spell range and sufficient mana before issuing a cast. Busy or not-ready spells receive a short preparation wait, up to 1.5 seconds. The first locally valid living, non-linkdead target in the primary/fallback priority list is selected; a selected target that is out of range produces a skip, rather than automatically searching later targets for a closer one.
- **Confirm:** `attempt` sends one MQ2Cast request for the specific gem and target ID. MQ2Cast handles targeting and standing; CHRot does not send redundant targeting or memorization commands. The worker confirms the local spell and MQ2Cast effect are Complete Heal. Retries are revalidated, limited to two requests per token and spaced at least two seconds apart. If the plugin stays busy without confirming a cast, the manager's timeout stops the rotation rather than issuing a competing token.
- **Spacing:** A successful cast starts a local timer at confirmation. The worker yields after the selected interval, even if a cast ends early. Failed validations yield with a skip reason; after a roster's worth of failed attempts, the manager backs off for two seconds before retrying.
- **HP cancellation:** If a CH cast is confirmed, the watcher tracks its original target. It gets one evaluation opportunity in the final second. When cancellation is enabled, the worker reads that target's HP and requests `/stopcast` only at or above the configured threshold. When disabled, it does not read target HP for this decision. The watcher clears on cast end, a changed spell, detected timer reset or worker stop. A live tank swap applies to future casts, not the cast being watched. Late cancellation remains best-effort under lag and client scheduling.
- **Meditation:** `meditate` checks at most once per second while armed, leased, not holding a token and not casting. It may sit below 99% mana or stand above 99%. Stopped and unassigned clerics do not automatically sit or stand. CHRot is not designed to arbitrate other healing scripts or guarantee that a simultaneous manual CH is distinguishable.

## 6. Live lineup and settings changes

The manager owns the roster. Workers do not independently add or remove their peers.

`requestTransfer`, `removeMember` and `processTransfer` coordinate one change at a time:

- Removing a cleric that holds the token waits for its valid yield first. A non-holder can be removed from the lineup immediately. The manager sends a unique halt and waits for matching idle confirmation; a previously started heal may finish. Removing the last member stops the rotation.
- Adding a freshly idle worker uses a configuration acknowledgement, then an arm-join request with the current epoch and sequence baseline. The manager appends it only after a fresh armed report. This prevents an older token from being accepted as a new turn.
- During a transfer, conflicting settings and lineup operations are locked. If the transaction times out or a worker becomes uncertain, stop rather than guess its membership. Stale-reporting workers require reconnection or a stop before live reassignment.

Live target, spacing, HP threshold and cancellation changes are propagated to active workers using the current epoch. Fallback priority and roster reordering are supported while stopped. The script does not continuously synchronize every setting; a lost live update may need to be reapplied and checked.

## 7. Stop, disconnect and exit behavior

The manager has five rotation states: Stopped, Starting, Running, Stopping and Unconfirmed.

| Situation | Response |
| --- | --- |
| No eligible next worker | Wait and retry with a two-second backoff. Stop if no armed worker remains for approximately eight seconds. |
| Missing handoff | Once its deadline expires (the larger of 15 seconds or spacing plus 10 seconds), stop rather than speculate that the next cleric should cast. |
| Stop requested | Clear turn ownership, halt active and pending-transfer members, wait for fresh idle reports matching the halt nonce. Existing heals may finish. |
| Stop not confirmed in 30 seconds | Enter Unconfirmed. Do not start another rotation until the operator resolves the workers and confirms Stop. |
| Manager or worker zones or leaves the game | Stop scheduling according to zone/lease checks; never automatically resume. |
| Manager disconnects or is hard-stopped | Worker lease expires after 30 seconds without renewal. Existing plugin activity may finish. A frozen client needs to resume or be checked manually. |

The manager renews the worker lease every ten seconds during a running rotation. This is a connectivity safeguard, not a test of physical attendance. The player must remain present and stop before stepping away. There is no automatic time-based presence check or ability to certify attended use.

### Application shutdown

Window X, Exit CHRot and the manager's /chrot exit command share the same shutdown path. `beginExit` stops the rotation before the next rotation tick. `processExit` waits for confirmed idle and requests graceful unload of all known reported workers, including unassigned workers and loads that were in flight at exit. Each idle, unarmed worker removes its own command binding before sending a bye message. The manager saves settings and removes its UI and binding once the known workers have confirmed exit.

If the stop is unconfirmed or the unload phase exceeds 45 seconds, the manager stays open and names the unresolved workers. Earlier loads that never reported are listed separately for manual verification. The confirmation is application-level; it cannot remotely prove that a frozen or unknown process is gone. Normal Stop Rotation leaves workers loaded.

## 8. Interface and performance

The ImGui callback is a presentation layer. `draw` takes an already-prepared snapshot, displays it and queues user actions through `enqueue`. It can update UI input drafts, but it does not query TLOs, execute MQ commands, perform network queries, serialize settings or wait for workers. `processIntents` handles queued UI work outside that callback. The manager main loop also advances the state machine, manages lifecycle operations, handles saving and refreshes snapshots. Incoming DanNet commands are processed by the command binding outside the render callback; for example, a valid yield can trigger dispatch.

| Work | Schedule |
| --- | --- |
| Manager main-loop sleep | 100 ms |
| UI snapshot / primary tank HP | 250 ms when UI is open |
| Worker status | State, cast, token or phase changes, or a five-second heartbeat |
| Status considered fresh | Less than 15 seconds old |
| Worker loop sleep | 50 ms with token/watch, 100 ms armed, 250 ms idle |
| Lease renewal | Every ten seconds while running |
| Mana sample and history | Every five seconds while running, trailing two minutes |
| Trend/summary cache | One second; at least 30 seconds of samples required |
| Meditation checks | At most once per second when eligible |
| Discovery | Startup and explicit refresh only |
| Configuration save | Debounced by 700 ms, with a final save attempt on exit if dirty |

Periodic worker status messages, explicit settings changes and handoffs scale with the number of clerics. The table describes configured intervals, not measured network throughput or frame rate. Actual overhead on different MQ clients and box counts still needs measurement.

### Mana analytics

`sampleMana` uses current-epoch worker status to collect mana percentages. `calculateTrend` fits a straight line to mana percentage over elapsed minutes (ordinary least-squares slope). Below -0.5 percentage points per minute is draining; above +0.5 is gaining; otherwise stable. The manager averages available trends and highlights the worst one. Dividing current mana by a negative rate of change gives an approximate time to depletion; the earliest estimate is shown for the rotation. Membership and spacing changes reset history. This is advisory, not an automatic healing controller or prediction guarantee.

## 9. Configuration and trust boundaries

Configuration is local to the server and manager in the MQ config directory. The saved schema contains the cleric pool, ordered lineup, rotation name, primary and fallback targets, spacing, cancellation setting and threshold. It does not persist a running epoch, token, lease or ownership state. Startup is always stopped with no automatic worker launches.

`readConfig` loads the expected Lua data table in an empty environment and validates schema, values and membership. An invalid config disables saves rather than replacing it with defaults. `saveConfig` uses MQ's `mq.pickle`. The config is a trusted local Lua file, not an untrusted input format or a resource-limited sandbox. Saves are not transactional. No external package installer, HTTP service, telemetry or credential storage is included; the script uses the operator's existing DanNet configuration.

The handoff checks are practical safeguards under normal trusted-network operation. There is no authenticated sender identity, distributed consensus, persistent fencing across process restarts or guarantee of exactly-once message delivery. Do not run competing managers for the same clerics. A client whose Lua loop is frozen cannot enforce its own lease until it resumes. These limitations matter for testing and support.

## 10. Source walkthrough for reviewers

All runtime functions are in chrot/init.lua. This index groups the major areas for review; it is not a substitute for reading every function.

| Area | Functions to review |
| --- | --- |
| Identity and communication | `validName`, `peerAddress`, `send`, manager and worker `/chrot` bindings |
| Saved settings | `readConfig`, `saveConfig`, `markDirty` |
| Discovery/lifecycle | `verifiedClass`, `sanitizeClericPool`, `discover`, `requestWorker`, `processLifecycle` |
| Rotation state | `start`, `stop`, `dispatch`, `routeToken`, `tickRotation` |
| Live roster and settings | `requestTransfer`, `removeMember`, `processTransfer`, `setWorkerOption`, `setting` |
| Worker execution | `acceptToken`, `armWorker`, `handoff`, `validateCast`, `attempt`, `pulse`, `meditate`, `leaseValid`, `stopWorker` |
| Mana and presentation | `sampleMana`, `calculateTrend`, `cachedManaTrend`, `manaSummary`, `refreshSnapshot`, `enqueue`, `processIntents`, `draw` |
| Shutdown | `beginExit`, `processExit`, `abortExit`, worker bye handling |

## 11. Reference material and review status

Reference links consulted during development:

- [RedGuides resource rules](https://www.redguides.com/community/help/resourcerules/)
- [MacroQuest Lua API](https://docs.macroquest.org/lua/) and [macro-to-Lua guide](https://docs.macroquest.org/lua/macro-to-lua/)
- [MQ configuration](https://docs.macroquest.org/lua/pickle/), [character data](https://docs.macroquest.org/reference/data-types/datatype-character/) and [spawn data](https://docs.macroquest.org/reference/data-types/datatype-spawn/)
- [DanNet TLO](https://www.redguides.com/docs/projects/mq2dannet/tlo-dannet/) and [/dexecute](https://www.redguides.com/docs/projects/mq2dannet/cmd-dexecute/)
- [MQ2Cast](https://www.redguides.com/docs/projects/mq2cast/), [Cast datatype](https://www.redguides.com/docs/projects/mq2cast/datatype-cast/) and [/casting](https://www.redguides.com/docs/projects/mq2cast/cmd-casting/)
- [MQ API definitions](https://github.com/macroquest/mq-definitions)

These are references for review, not a new claim of compliance or API verification. The reference-repository checkouts prescribed in REDGUIDES.md were not completed due to certificate-chain failures. Complete them on a trusted developer machine, check actual installed MQ/Lua APIs, review the source line by line and test on an independent setup. Confirm the attended-use design with RedGuides before public submission. See [TESTING.md](TESTING.md) and [VALIDATION.md](VALIDATION.md) for the remaining work. Earlier source provenance and version-specific development records are retained in the validation record and archived builds; this overview focuses on the current runtime.
