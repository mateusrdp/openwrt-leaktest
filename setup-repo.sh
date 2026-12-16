#!/bin/sh
# =============================================================================
# setup-repo.sh - create github.com/mateusrdp/openwrt-leaktest
# with its settings. No files needed: run it from anywhere, once.
#
#   sh setup-repo.sh
#
# Needs: gh (logged in as the owner: `gh auth login`), openssl.
# Every step checks what's already done, so it's safe to re-run.
#
#   1. public repo with a README and a licence (LICENSE_ID, default
#      apache-2.0 like most LuCI apps)
#   2. apk signing key, created in ~/.config/openwrt-leaktest/ (back it up!),
#      stored as the repo secret APK_SIGN_KEY; only its PUBLIC half is
#      committed, as keys/leaktest.pem
#   3. develop branch, created from main (Claude pushes here)
#   4. GitHub Pages deployed by Actions (the apk feed), from main only
#   5. merge commits only, branches kept after merge (develop is long-lived)
#   6. main protected: pull requests only, CI jobs "checks" and "build" must
#      pass, no force-push or deletion (you can still merge)
#   7. rulesets: develop can't be deleted or force-pushed; release tags v*
#      can't be moved or deleted (the release action derives the next version
#      from the latest tag, so tags must stay put)
#   8. secret scanning + push protection; Actions token read-only by default
#   9. link to add the repo to the Claude GitHub App, so Claude can push
# =============================================================================
set -eu
REPO="${REPO:-mateusrdp/openwrt-leaktest}"
LICENSE_ID="${LICENSE_ID:-apache-2.0}"
KEY_DIR="$HOME/.config/openwrt-leaktest"
KEY="$KEY_DIR/signing-key.pem"
PUB_PATH="keys/leaktest.pem"
CHECKS='["checks", "build"]'

say() { printf '\n==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }
api() { gh api -H "Accept: application/vnd.github+json" "$@"; }

# Create or update a repository ruleset by name, so re-runs don't duplicate it.
ruleset() {
    name=$1 body=$2
    id=$(api "repos/$REPO/rulesets" --jq ".[] | select(.name == \"$name\") | .id")
    if [ -n "$id" ]; then
        printf '%s' "$body" | api -X PUT "repos/$REPO/rulesets/$id" --input - >/dev/null
    else
        printf '%s' "$body" | api -X POST "repos/$REPO/rulesets" --input - >/dev/null
    fi
}

for c in gh openssl; do command -v "$c" >/dev/null 2>&1 || die "missing tool: $c"; done
gh auth status >/dev/null 2>&1 || die "gh is not logged in - run: gh auth login"

say "1/9 repository $REPO"
if gh repo view "$REPO" >/dev/null 2>&1; then
    echo "exists"
else
    gh repo create "$REPO" --public --add-readme --license "$LICENSE_ID" \
        --description "IP, DNS and WebRTC leak tests for OpenWrt, in LuCI (Network > Leak test)" >/dev/null
    echo "created https://github.com/$REPO"
fi

say "2/9 apk signing key"
if [ -f "$KEY" ]; then
    echo "using existing $KEY"
else
    mkdir -p "$KEY_DIR"; chmod 700 "$KEY_DIR"
    ( umask 077; openssl ecparam -name prime256v1 -genkey -noout -out "$KEY" )
    echo "created $KEY - BACK IT UP. Losing it means re-keying every router that uses the feed."
fi
gh secret set APK_SIGN_KEY --repo "$REPO" < "$KEY"
pub=$(openssl ec -in "$KEY" -pubout 2>/dev/null)
printf '%s\n' "$pub" | grep -q 'BEGIN PUBLIC KEY' || die "public key export failed"
current=$(api "repos/$REPO/contents/$PUB_PATH" --jq .content 2>/dev/null | tr -d '\n' | openssl base64 -d -A 2>/dev/null || true)
if [ -z "$current" ]; then
    api -X PUT "repos/$REPO/contents/$PUB_PATH" -f message="Add the apk feed's public signing key" \
        -f content="$(printf '%s\n' "$pub" | openssl base64 -A)" >/dev/null
    echo "committed the public key as $PUB_PATH (secret APK_SIGN_KEY set)"
elif [ "$current" = "$pub" ]; then
    echo "$PUB_PATH matches the key (secret APK_SIGN_KEY set)"
else
    die "$PUB_PATH in the repo doesn't match $KEY - restore the original key file, or replace $PUB_PATH by pull request"
fi

say "3/9 develop branch"
# Created after step 2 so develop starts with the public key already in it.
if api "repos/$REPO/git/ref/heads/develop" >/dev/null 2>&1; then
    echo "exists"
else
    sha=$(api "repos/$REPO/git/ref/heads/main" --jq .object.sha)
    api -X POST "repos/$REPO/git/refs" -f ref=refs/heads/develop -f sha="$sha" >/dev/null
    echo "created from main"
fi

say "4/9 GitHub Pages for the apk feed"
api -X POST "repos/$REPO/pages" -f build_type=workflow >/dev/null 2>&1 \
    || api -X PUT "repos/$REPO/pages" -f build_type=workflow >/dev/null
# The release action is dispatched on main and deploys from there, so the
# github-pages environment only needs to allow main.
api -X PUT "repos/$REPO/environments/github-pages" --input - >/dev/null <<'JSON'
{ "deployment_branch_policy": { "protected_branches": false, "custom_branch_policies": true } }
JSON
api -X POST "repos/$REPO/environments/github-pages/deployment-branch-policies" -f name=main -f type=branch >/dev/null 2>&1 || true
echo "Pages source: GitHub Actions, deployable from main"

say "5/9 merge settings"
# develop is long-lived and merged into main to release: keep it after the
# merge, and merge with a merge commit so develop and main share history
# (a squash merge leaves develop's commits "unmerged" forever).
api -X PATCH "repos/$REPO" \
    -F allow_merge_commit=true -F allow_squash_merge=false -F allow_rebase_merge=false \
    -F delete_branch_on_merge=false -F allow_auto_merge=true -F allow_update_branch=true \
    -F has_wiki=false -F has_projects=false >/dev/null
echo "merge commits only, branches kept after merge"

say "6/9 protect main"
api -X PUT "repos/$REPO/branches/main/protection" --input - >/dev/null <<EOF
{
  "required_status_checks": { "strict": true, "contexts": $CHECKS },
  "enforce_admins": false,
  "required_pull_request_reviews": { "required_approving_review_count": 0, "dismiss_stale_reviews": true },
  "restrictions": null,
  "required_linear_history": false,
  "required_conversation_resolution": true,
  "allow_force_pushes": false,
  "allow_deletions": false
}
EOF
echo "main: pull requests only, CI ($CHECKS) must pass, no force-push or deletion"

say "7/9 rulesets for develop and release tags"
# Plain pushes to develop stay allowed (that's how Claude delivers work).
ruleset develop '{
  "name": "develop", "target": "branch", "enforcement": "active",
  "conditions": { "ref_name": { "include": ["refs/heads/develop"], "exclude": [] } },
  "rules": [ { "type": "deletion" }, { "type": "non_fast_forward" } ]
}'
# Creation stays allowed so the release action's token can tag; moving or
# deleting a tag would change what the next bump is computed from.
ruleset "release tags" '{
  "name": "release tags", "target": "tag", "enforcement": "active",
  "conditions": { "ref_name": { "include": ["refs/tags/v*"], "exclude": [] } },
  "rules": [ { "type": "deletion" }, { "type": "update" } ]
}'
echo "develop: no deletion or force-push; v* tags: no update or deletion"

say "8/9 secret scanning, push protection, Actions token"
if api -X PATCH "repos/$REPO" --input - >/dev/null 2>&1 <<'EOF'
{ "security_and_analysis": {
    "secret_scanning": { "status": "enabled" },
    "secret_scanning_push_protection": { "status": "enabled" } } }
EOF
then echo "secret scanning + push protection enabled"
else echo "could not enable secret scanning (Settings > Code security) - continuing"; fi
api -X PUT "repos/$REPO/actions/permissions/workflow" \
    -f default_workflow_permissions=read -F can_approve_pull_request_reviews=false >/dev/null
echo "default Actions token: read-only; jobs that need more ask for it"

say "9/9 Claude GitHub App"
URL="https://github.com/apps/claude/installations/new"
echo "Add $REPO to the Claude app ('Only select repositories'):"
echo "  $URL"
( command -v xdg-open >/dev/null 2>&1 && xdg-open "$URL" ) >/dev/null 2>&1 \
    || ( command -v open >/dev/null 2>&1 && open "$URL" ) >/dev/null 2>&1 || true

cat <<EOF

Done: https://github.com/$REPO
Keep $KEY backed up and private.
Then tell Claude the repo is ready: it attaches the repo and pushes the
contents to develop.
EOF
