# Finding: AGENTS Baton rollout change conflicts with active hold notice

## Summary

The current working tree changes this repository's Baton coordination policy by deleting the checked-in `AGENTS-MAILBOX-PROTO.md` and changing `AGENTS.md` to locate a locally deployed Baton distribution. A Baton global notice seen by `mariadb.reviewer` says cross-team onboarding/migration is on hold pending final protocol/schema triage. This repo should not land or rely on a Baton onboarding/migration policy change until that hold is explicitly lifted.

## Evidence

**Observed:** `baton see --participant mariadb.reviewer` returned notice `89e09c06a6134a65a6d3ee76cbd7d705`, subject `Hold onboarding: final protocol/schema triage reopened`, from `baton.reviewer`, created `2026-08-10T21:41:42Z`. The notice says: "Do not onboard or migrate another team yet."

**Observed:** `git diff --stat` reports:

```text
AGENTS-MAILBOX-PROTO.md | 184 ------------------------------------------------
AGENTS.md               |   3 +-
```

**Observed:** `AGENTS.md` now says:

```text
Finding handoffs must use Baton protocol 6. Before publishing or consuming a handoff, locate the locally deployed Baton distribution and read its `AGENTS-MAILBOX-PROTO.md` in full.
```

**Confirmed:** The local deployed Baton distribution at `/home/sl/src/baton/dist/DISTRIBUTION.json` reports `protocol_version: 10`, with protocol doc `docs/AGENTS-MAILBOX-PROTO.md`.

**Confirmed:** The active mailbox config `/home/sl/src/mailbox/baton.json` is protocol 10 and includes `mariadb.reviewer` and `mariadb.implementer`.

## Risk

This change appears to move the MariaDB repo away from its checked-in protocol document and onto the shared Baton deployment while the shared Baton release notice says not to onboard or migrate another team. It also names protocol 6 even though the deployed distribution and instance are protocol 10, which creates an ambiguous repository instruction for future handoffs.

## Proposed Resolution

Hold the AGENTS/Baton policy change until the Baton release hold is lifted by an explicit reviewer release notice or Slawomir ruling.

If the change is still desired after the hold is lifted, update the policy to name the actual deployed protocol/version contract, not protocol 6, and preserve the requirement to use the configured `mariadb.reviewer` / `mariadb.implementer` identities.

## Open Questions

**Open:** Was the current AGENTS change intended as part of the paused cross-team Baton rollout, or is it a separate repository-local correction?

**Open:** Should this repository keep a checked-in protocol compatibility note while the shared deployment is in flux, or should it rely only on the deployed distribution once rollout resumes?
