# Owner rulings

Append-only. Each entry: date, who decided, the Job. A changed decision is a new entry naming what it supersedes.

- 2026-12-27 owner (Job 000): "steps approved" -- adopt drift 0.40.0 and move this repository to Baton as a host Run: install the instance, clean up the old conventions, reseal, run the gates. The owner commits before anything is deployed to staged.
- 2026-12-27 owner (Job 000): "we are NOT a certifier"; another team certifies everything together -- do not add our key as a certifier for `mariadb.failpoint.proxy.*` in `drift/trust.json`. Confirmed the same day ("we cannot certify") after team drift reported that the certification run signs with the same key, so `verify-app` against our trust store rejects certified proxies too. That rejection is expected; check the proxy against the author key instead: `drift verify-app --author-pubkey-b64 "$(cat drift/mariadb-failpoint-proxy.author-pubkey.b64)" <app dir>`.
