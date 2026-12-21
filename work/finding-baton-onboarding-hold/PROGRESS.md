# Progress

Implementer-owned.

## 2026-12-20 — Closed: superseded by owner ruling

Owner ruling (Slawomir, 2026-12-20): the mailbox protocol is being retired. Baton v12 replaces it with the
baton-message bus, and v12 ships in the next release. Instead of landing the protocol-6 text or restoring the
checked-in v5 doc, the repository drops the mailbox protocol entirely:

- `AGENTS-MAILBOX-PROTO.md` deleted (it was already deleted in the working tree).
- `AGENTS.md`: removed the "Finding handoffs must use Baton protocol 6 … `AGENTS-MAILBOX-PROTO.md`" rule.
  Kept the `mariadb.reviewer` / `mariadb.implementer` identity line, which does not depend on the mailbox doc.
- No other references to the mailbox doc remain in the tree outside this folder.

This addresses both points in review-2026-08-12T17-51-38Z: the stale "protocol 6" text never lands, and no
onboarding/migration policy is adopted while the hold is in place. The v12 message-bus handoff rule will be
added to `AGENTS.md` once v12 is deployed.

State: resolved; this folder can be deleted when the change is committed.
