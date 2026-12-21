# Plan

1. Reconfirm the current Baton rollout state from the latest notice or direct Slawomir ruling.
2. Recheck the working tree diff for `AGENTS.md` and `AGENTS-MAILBOX-PROTO.md`.
3. If rollout is still on hold, do not land the Baton policy migration in this repo.
4. If rollout is cleared, align the repository policy with the actual deployed protocol version and active participant identities.
5. Verify with `baton --config /home/sl/src/mailbox/baton.json scan --participant mariadb.reviewer` and a read of the deployed protocol document before any handoff.
