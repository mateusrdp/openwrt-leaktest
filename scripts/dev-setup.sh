#!/bin/sh
# =============================================================================
# dev-setup.sh - prepare a working copy for development (humans and Claude).
#
# Runs at the start of every Claude Code session (SessionStart hook in
# .claude/settings.json); run it by hand after any fresh clone. Idempotent and
# never fails the session: missing tools are reported, not fatal.
#
#   1. activates the secret-guard pre-commit hook. core.hooksPath is per-clone
#      git config, so a fresh clone does NOT have it until this runs
#   2. checks the tools the local checks need. Installs missing ones with apt
#      ONLY when already root (a disposable sandbox); never uses sudo.
#      ucode isn't packaged for Debian/Ubuntu: build it as in ci.yml and pass
#      its build directory to tests/run.sh.
# =============================================================================
cd "$(git rev-parse --show-toplevel 2>/dev/null || dirname "$0")" || exit 0

git config core.hooksPath .githooks 2>/dev/null
chmod +x .githooks/pre-commit scripts/*.sh setup-repo.sh tests/stubs/curl 2>/dev/null

need=
for t in shellcheck jq node; do command -v "$t" >/dev/null 2>&1 || need="$need $t"; done
if [ -n "$need" ] && [ "$(id -u)" = 0 ] && command -v apt-get >/dev/null 2>&1; then
    # $need is a word list on purpose; node comes from the nodejs package
    # shellcheck disable=SC2086
    pkgs=$(printf '%s\n' $need | sed 's/^node$/nodejs/')
    # shellcheck disable=SC2086
    { apt-get install -y -q $pkgs || { apt-get update -q && apt-get install -y -q $pkgs; }; } >/dev/null 2>&1
fi

missing=
for t in shellcheck jq node; do command -v "$t" >/dev/null 2>&1 || missing="$missing $t"; done
if [ "$(git config core.hooksPath)" = .githooks ]; then hook=active; else hook=NOT-ACTIVE; fi
echo "dev-setup: secret-guard hook $hook"
[ -z "$missing" ] || echo "dev-setup: missing for the local checks:$missing"
exit 0
