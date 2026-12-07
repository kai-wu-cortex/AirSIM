# Failed outgoing call loses its source device

## Device evidence

Read-only capture on 2026-12-06, iPhone Air build 212 and Redmi standalone build 146:

- At 20:31:54 CST, CallKit started an outgoing attempt to the service number 10000. At 20:31:55 it ended as failed.
- The persisted estimated record had a `callkit:<UUID>` identity, no source agent, no SIM index and no connected timestamp. Older calls to that number retained their respective device identities.
- The detail page groups by phone number and uses the latest record for the header and callback. Thus the new unscoped failure hid the older device label and the callback failed with `missingDevice`.
- iPhone and Redmi logs show successful signed LAN health requests around the failure. Redmi's retained application log contains no corresponding dial command in that interval. This points to failure before device command dispatch; it does not identify the precise iOS exception.
- The read-only Redmi SIM diagnostic currently returns one account, physical index 1 (SIM 2), subscription 9. This is a current snapshot, not proof of the historical card used.
- Current settings still use the Alibaba ECS Relay. No server configuration was changed.

Private raw logs and preferences are kept outside Git. Do not publish them.

## Fix

- Bind the explicit, paired outgoing device to the current CallKit history UUID before preflight or asynchronous route work can fail.
- Capture a SIM index only from an exact, unique match of the command account. An unknown/negative slot cannot erase a known one, and another device or stale UUID cannot overwrite the attempt.
- The common cloud fast path now carries the submitted slot index into the cloud history binding, matching the slower status-fetch path.
- Existing unscoped history remains honest: do not assign it to today's selected phone or to another record with the same number. Its callback opens the dial page with the number prefilled and asks the user to confirm the device and SIM and tap Dial. It does not initiate a call.
- Persist a privacy-limited outgoing-failure diagnostic before CallKit resets its state: UUID, error type/domain/code, classified reason, and whether source/slot were recorded. No phone number or SIM account identifier is logged.

## Validation

- Production history snapshot and UUID binding smoke test: 17 checks.
- SIM selection/callback: 22 XCTest cases passed.
- Local history preservation: 11 XCTest cases passed.
- CallKit incoming/Focus filtering: 40 assertions passed.
- Full iPhone, Watch and extension simulator build succeeded (Debug; unsigned).
- Diff whitespace check passed.
- No calls, SMS, device data rewrites, Relay deployments or installations were performed for this investigation.

The missing-source defect is reproducible from code and captured history. The original pre-dispatch dial rejection still needs a specific error from the enhanced diagnostic; do not label all call failures or SIM issues as resolved.
