# CLAUDE.md - working in openwrt-leaktest

IP, DNS and WebRTC leak tests for OpenWrt: LuCI > Network > Leak test, plus
`/usr/bin/leaktest` on the router. The browser test runs in the page (the
browser is the device being tested); the router collects ipleak.net's DNS
result, looks up networks and runs its own test (rpcd ucode plugin).

## Hard rules

1. **Generic package.** Nothing specific to one person's network goes here:
   no real addresses, AS numbers, hostnames or ISP names. Tests use the
   documentation ranges (192.0.2.0/24, 198.51.100.0/24, 203.0.113.0/24,
   2001:db8::/32) and private AS numbers (64496-64511, 65536+).
2. **Never commit secrets.** `scripts/check-secrets.sh` enforces this
   (pre-commit hook + CI over the whole history). If it blocks something,
   remove it; never weaken the scanner or bypass the hook.
3. **Nothing from a caller reaches a command line unvalidated.** The module
   builds every curl argument from validated sessions and addresses or from
   values it generates.
4. **Tests contact third parties only when the user presses a button** or
   runs `leaktest`. Every service used is named on the page and in the
   README; adding one means updating both.
5. Router code is ucode (`ucode-mod-fs`, `ucode-mod-uci`) plus `curl`. No
   shell scripts on the router, no other runtime dependencies.

## How work flows

- `scripts/dev-setup.sh` runs at session start. If it reports the hook as
  NOT-ACTIVE, stop and fix that before committing.
- **All work is committed and pushed to `develop`** (owner's decision).
  Run the checks below first; CI (`ci.yml`) runs on every push to develop.
- **`main` is the release branch.** The owner merges develop into main
  (pull request; CI must pass) and runs the release workflow by hand.
- **Never push to `main`, merge, create tags or releases, run workflows, or
  touch repo secrets.**

## Before every commit

```sh
sh scripts/check-secrets.sh --all
shellcheck -s sh scripts/*.sh setup-repo.sh .githooks/pre-commit tests/run.sh tests/stubs/curl
for f in .claude/settings.json luci-app-leaktest/root/usr/share/*/*/*.json; do jq empty "$f"; done
sh tests/run.sh <ucode build dir>   # build ucode as in ci.yml; compiles nothing itself
```

CI also compiles the module, CLI and rpcd plugin and syntax-checks the LuCI
view. New router behaviour gets a test in `tests/run.uc` (extend the fake
ipleak.net in `tests/stubs/curl` as needed).

## Layout

```
leaktest/files/leaktest.uc       /usr/share/ucode/leaktest.uc: lookups, collect, IP info, analysis
leaktest/files/leaktest.cli      /usr/bin/leaktest
leaktest/files/leaktest.config   /etc/config/leaktest (ISP AS numbers, STUN servers)
luci-app-leaktest/               LuCI page (view/leaktest/main.js), rpcd plugin luci.leaktest, ACL, menu
tests/run.sh, tests/run.uc       offline tests
tests/stubs/curl, uci.uc         fake ipleak.net and uci
scripts/check-secrets.sh         secret guard
setup-repo.sh                    creates/configures the GitHub repo (already run; re-runnable)
.github/workflows/ci.yml         checks + build (develop, pull requests, and for releases)
.github/workflows/release.yml    manual: bump from the latest tag, build main, publish
```

## Release

The owner runs `release.yml` on main and picks `major`, `minor` or `patch`.
It takes the latest `vX.Y.Z` tag (none: `v0.0.0`), bumps that part, builds
main through `ci.yml` with that version written into the Makefiles (not
committed: they keep `PKG_VERSION:=0.0.0`), then publishes:

- a GitHub Release `vX.Y.Z` with the `.apk` files (creating the tag);
- the signed apk feed on Pages.

So there is no version to bump on develop. Release tags can't be moved or
deleted (ruleset).

## ipleak.net API (as used)

- `https://<session>-<label>.ipleak.net/dnsdetection/`: session = 40 chars
  `[a-z0-9]`, label = fresh per request. Answers JSON whose `ip` object is
  keyed by every resolver address seen for the session.
- `https://ipleak.net/json/<ip>`: `as_number` ("AS1234"), `isp_name`,
  `country_name`, `country_code`, `city_name`, `ip`.
- `https://ipv4.ipleak.net/json/`, `https://ipv6.ipleak.net/json/`: the
  caller's own address, one family each.
- Collecting with `--connect-to <session-host>:443:ipleak.net:443` assumes
  the wildcard names are served by the same hosts as ipleak.net. Verify on a
  router when anything changes.
