# PR #56: durable notification / inbox SMS reconciliation

Upstream: JaseaLiag/AirSIM, commit ccecefbba8c1b8ad6c24252b9eb0b774292420ca.
Integrated on top of develop 33e5a89 in an isolated worktree. No PR #60 changes.

## Problem and resulting behavior

A notification could be sent after a 2-second wait, while the normal inbox scanner runs every 30 seconds. The native copy then had a different delivery ID and created a duplicate. In-memory matching was lost on restart, and the existing 5-minute sender/body notification filter could discard a second real notification-only SMS.

The Android SMS store now atomically saves a bounded correlation ledger with queue records. Each native SMS can match at most one notification, and vice versa. Matching requires the normalized sender, trimmed complete body, receipt times within 5 seconds, compatible known SIM labels, and exactly one candidate. It never merges two native deliveries or two distinct notification deliveries. Ambiguous matches remain separate rather than discarding data.

Legacy native IDs omit SIM. When a known slot conflicts with an existing identity, the store persists a separate opaque alias rather than dropping the second SIM message; repeats resolve by native ID and slot. The alias does not encode a plaintext SIM suffix.

The first persisted delivery ID remains canonical. Native metadata enriches that row even after a 30-second scan delay or process restart. A late enrichment does not requeue an already sent cloud push or trigger notification forwarding again. If the local row was acknowledged/pruned, a native SIM enrichment is exposed once under the original ID so the iPhone can update it without changing read/deletion identity. Receipts retain hashes and IDs, not duplicate sender/body plaintext, and are capped at 512 entries / 24 hours. Private correlation fields never enter the wire payload.

Notification repost identity uses the notification key and the MessagingStyle message timestamp when available. Without MessagingStyle it falls back to post time; OEM reposts that change all identity evidence may remain distinct. Correlation is intentionally conservative; truncated bodies, display names with no matching address, multiple plausible SIMs, or observations outside the bounds can remain unmatched. Previously stored duplicates are not bulk-deleted.

An already displayed APNs notification is not rewritten. Later SIM metadata is visible when AirSIM next synchronizes the Agent inbox. No Relay deployment or new iOS protocol is required. Existing iOS ingestion preserves read/deleted state for the canonical delivery ID.

## Validation

- Pure correlation policy: 8 checks. Durable store integration: 51 checks with real org.json.
- Native-first and notification-first (30-second delay), restart after local/cloud acknowledgment, SIM enrichment, notification-only reposts, same-content legitimate messages, conflicting/ambiguous dual SIM, concurrent arrival, storage failure, bounded ledger and pure-local egress restriction.
- iOS SMS identity smoke: 70 checks, including read/delete preservation across late native enrichment. The runner now includes the production E2E models required by SIM labels.
- Android full JVM suite and debug APK build; no real calls or SMS are initiated.

Real-device notification/broadcast/inbox coexistence remains an acceptance check; do not treat unit tests as an OEM device reproduction.
