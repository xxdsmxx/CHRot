# CHRot Lite — Testing guide

Version 2.0-beta

Use this guide to check how CHRot Lite works on your own setup. Start with the basic tests below. You don't need a raid or a large box crew. If you use multiple computers or have a larger cleric lineup, the additional tests cover those setups too.

Please test while actively playing, in a safe area, with a backup healing plan. Don't test disconnects, failed casts or application shutdown for the first time during a difficult fight. Use the same CHRot version on every computer.

## Before you begin

- Follow the installation instructions in [README.md](README.md).
- Stop and unload any older CHRot scripts and back up your existing settings before upgrading.
- Make sure DanNet is loaded on the manager and clerics, MQ2Cast is loaded on the clerics, and Complete Heal is memorized.
- Disable other automated healing/casting scripts on the participating clerics.
- Choose a safe heal target. A full-health target is fine for testing; turn HP cancellation off initially so you can observe completed casts.

## Part 1 — Basic testing (about 15–25 minutes)

Work through the checks that apply to your setup. You can use the checkboxes to keep track of your own progress. If something doesn't work, check the manager's status message rather than repeatedly pressing Start.

### Test 1 — Startup and discovery

- [ ] On your manager character, type /lua run chrot into the MQ window. The manager opens in a stopped state and no clerics automatically start casting or loading.
- [ ] Verify the window is readable. Resize it if needed. Confirm clerics are discovered, but online druids, shamans and other non-clerics aren't added to Unassigned Clerics.
- [ ] Click Discover Clerics to refresh. Check that it finds available clerics without continually rescanning.
- [ ] Click Load next to one cleric. Wait until the manager shows its mana and Ready status. Check /lua ps on that cleric to confirm that CHRot is running.
- [ ] Click Load All and confirm the other available workers load. Assign your clerics to the rotation.

Expected result: discovery, loading and assignment all work normally. If you use two computers, check clerics on both and ensure they have the same script version.

### Test 2 — Run a rotation

- [ ] Enter a heal target and click Apply target. Arrange your clerics using Up and Down while stopped.
- [ ] Use conservative cast spacing. For example, four clerics at 4.5 seconds, three at 4.5 seconds, or one at 14 seconds. Turn off Cancel CH at high HP.
- [ ] Click Start Rotation once. Watch at least three complete cycles, including the last cleric handing off to the first. Compare the displayed order to actual cast starts on all participating clients.
- [ ] Check Current Caster (green), Next Caster (blue), mana, casting status and the estimated handoff countdown. Earlier clerics may still be casting when the next turn starts.
- [ ] Click Stop Rotation. Already-started heals may finish, but no new turns should begin. Verify workers are idle and still loaded.
- [ ] Start and stop three times without restarting or reloading the scripts. Verify a single Start click works each time.

Expected result: heals go to the chosen tank in order, and the rotation approximately follows the selected start-to-start spacing. Note any large or repeated gaps and include which clerics were affected. Actual timing can vary with lag, casting availability and spell recovery.

### Test 3 — Adjust settings while running

- [ ] Change the spacing from, for example, 4.5 to 5.0 seconds. Observe several subsequent turns.
- [ ] Enter a different valid target and click Apply target. Future casts should use the new target; an already-started heal may finish on its original target.
- [ ] Turn on Cancel CH at high HP with a 90% threshold and use a target above that threshold. Check that the worker cancels near the final second, not at the beginning of the heal.
- [ ] Turn HP cancellation off again. CH should complete even when the target is at full HP, unless interrupted externally.
- [ ] Toggle Debug Mode and check that the additional details appear without disrupting healing.

Expected result: settings take effect without restarting. HP cancellation is optional and works only at the late check when enabled.

### Test 4 — Change the lineup

- [ ] While running, unassign a cleric that isn't currently holding the turn. Existing heals may finish; the remaining clerics should continue.
- [ ] Assign the same loaded cleric again. Wait for the transfer to complete, then verify it actually casts when its turn comes around.
- [ ] Repeat with the current caster. Wait for handoff and transfer completion before another change.
- [ ] If possible, repeat with clerics on different computers. Remove the final cleric in a safe test and confirm the rotation stops.

Expected result: clerics leave and rejoin cleanly, the remaining order continues, and no removed cleric starts new heals until reassigned. If a transfer cannot be confirmed, the rotation may stop rather than risk ambiguous membership.

### Test 5 — Mana analytics and range handling

- [ ] Restore your lineup and run the rotation for at least two minutes. Watch individual mana trends and the rotation-wide estimate when samples become available.
- [ ] Compare the displayed trend direction with actual mana. Change the spacing and observe the new trend after it has enough samples.
- [ ] Move one participating cleric out of CH range while keeping the other clerics in range. Check that the unavailable cleric is skipped or reported appropriately and no out-of-range cast is repeatedly requested. Bring it back into range and watch for the next eligible turn.
- [ ] When stopped, configure a valid fallback target. Start with a primary target absent or invalid; confirm the heal uses a valid fallback in the configured priority order. If a selected target is valid but too far away, a skip is expected, not automatic searching for a closer fallback.

Expected result: trends look plausible, mana history is refreshed when the roster or spacing changes, and unavailable clerics are handled safely. Mana estimates aren't guarantees, and recovery effects may change them.

### Test 6 — Unload, exit and saved settings

- [ ] Stop the rotation. Unload one idle worker, confirm it disappears from /lua ps on that client, then load it again.
- [ ] Keep one loaded cleric Unassigned. Start the remaining clerics, then click X during a cast. Wait for the manager to stop scheduling, confirm idle, unload the known workers and close.
- [ ] Check /lua ps on the manager and every participating cleric, including the unassigned cleric and both computers where applicable.
- [ ] Type /lua run chrot into the MQ window again. Check that the target, fallback settings, rotation name, order, spacing and HP options are saved. The rotation must be stopped and workers must not automatically load.
- [ ] Repeat shutdown using Exit CHRot (or /chrot exit on the manager). Test Unload All separately: the manager should stay open while the reporting workers unload.

Expected result: X and Exit CHRot both close the application cleanly; Stop Rotation leaves workers loaded. If stopping or unloading cannot be confirmed, the manager must report the issue rather than claim a clean exit. Do not assume Not Reporting means unloaded.

## Part 2 — Additional tests (as your setup allows)

Try the scenarios that apply to your setup. Skip anything you can't safely reproduce; you don't need to create a difficult encounter just to test a feature.

| Scenario | What to try | Expected result |
| --- | --- | --- |
| One cleric | Run at 12–14 seconds or slower. | Repeated turns; Current and Next may refer to the same cleric. |
| Larger lineup / multiple computers | Run seven or more ready clerics across your available clients; observe several full cycles. | All selected clerics take turns, including the wraparound, with no unexplained extra turns. |
| Cleric not ready | Leave an assigned worker unloaded and click Start Rotation. Then use Start Available Clerics. | Regular Start reports the missing worker; Start Available Clerics explicitly moves unavailable members to Unassigned. |
| Out-of-zone discovery | Manually load a cleric using /lua run chrot worker ManagerName, substituting your manager's character name. | A verified worker can report into Unassigned Clerics; it does not auto-start casting. |
| Unavailable spell or caster | Safely test missing CH gem, no mana, movement, a busy cleric, fear/stun where available, or interrupted casting. | Appropriate skip/backoff; no repeated cast attempts or interference with unrelated spells. |
| HP below threshold | Enable the HP option and use a safe target below the threshold at the late check. | CH completes; there is no second HP-based check if HP changes after that check. |
| Live removal during a cast | Unassign an actively casting cleric, including the current turn holder. | Existing heal may finish; HP watcher stops on worker halt; no new casts until reassigned. |
| Longer run | Continue a supervised session beyond 15 minutes where mana allows. | Rotation and live controls still work while attended; manual Stop ends scheduling. |
| Save / upgrade | With backups, restore an earlier valid config and upgrade all clients together. | Settings retained, startup stopped; no automatic worker launches. |

## Part 3 — Advanced testing

These optional checks are useful for troubleshooting and exploring less common scenarios. Test failures only in a safe area and stop or manually verify each worker afterwards.

### Recovery and edge cases

- [ ] Missing required plugin or invalid local server identity: verify informative startup failure and no healing commands. Test DanNet node name unavailable with same-server fallback routing, including a second computer where possible. Verify other-server peers are not included and non-cleric/manual unverified adds are rejected.
- [ ] Lost startup request or readiness report: verify bounded retries only for missing workers (up to three total attempts in eight seconds), named timeout and normal stop confirmation. Delayed startup must not revive retired ownership. Use a controlled test harness for packet-specific faults, not a live raid.
- [ ] Lost handoff from the current worker: verify timeout stops the rotation rather than speculatively passing the turn. Reconnect, check idle and retry Stop. Do not start another manager while ownership is uncertain.
- [ ] Disconnect an assigned worker and attempt Exit; verify a failed stop confirmation keeps the manager open. Test a disconnected loaded unassigned worker after Stop; verify the named worker remains unconfirmed at the unload timeout. Reconnect/reload, check /lua ps and retry. Also test a prior never-confirmed load and X immediately after Load All; verify warning/confirmation behavior.
- [ ] Hard-stop the manager with /lua stop chrot in a safe test only. Worker scheduling should cease after lease expiry (30 seconds from the last renewal, plus client scheduling time). Verify all clients manually, including frozen clients. Test zoning/loss of game state and no automatic resume.
- [ ] Confirm unrelated manual spells aren't canceled; test the actual MQ2Cast effect, casting name, spell readiness, gem/target syntax and cast timer units against the installed API. Check bounded retries, minimum two-second spacing between cast requests per worker and the two-second all-failed backoff.
- [ ] Repeat live remove/rejoin at least five times with various workers and a multi-PC setup. Test removing the final member, stale worker status (15 seconds), exact stop/transfer acknowledgements and duplicate/stale token rejection using mocked transport where appropriate.
- [ ] Back up configuration, test missing and malformed settings, verify invalid files aren't overwritten and server/manager config files remain separate. Confirm saved unassigned non-cleric/unknown legacy entries are cleaned up without losing offline assigned clerics.

### Performance and usability

- [ ] With the same box count, graphics settings, FPS caps and plugins, record a comparable five-minute sample for idle loaded workers, steady casts and live lineup changes. Note CPU usage, FPS/frametime, MQ/DanNet log activity and actual handoff timings. Compare with a prior tested build where available; never run builds concurrently.
- [ ] Check expanded/collapsed UI, initial sizing and saved layout after restart. Verify slider changes and button clicks do not flood commands; no periodic discovery or per-frame network requests. Validate render callback boundaries in source and use the offline simulations as additional evidence, not as a live benchmark.
- [ ] Run a low-risk supervised fight with backup healing only after the safe-area checks pass. Gradually extend to other situations if stable.

## Rollback

If needed, stop the rotation, confirm every worker is idle and unload all workers. Exit the manager, then check /lua ps on all participating clients. Reconnect or manually verify any unresolved worker before switching versions. Restore your backed-up CHRot folder and matching configuration on each computer. Do not mix versions or start a second manager while any prior worker ownership is uncertain.

This guide describes tests to perform, not a list of completed results. See [VALIDATION.md](VALIDATION.md) for the separate validation record.
