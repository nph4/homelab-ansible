#!/usr/bin/env bash
# Managed by homelab-ansible (playbooks/release-watch.yml)
#
# Watches a GitHub repo for a release that contains a given change, and tells an Uptime Kuma push
# monitor:
#   up    latest release is still $RELEASE_WATCH_BASELINE, or a newer one without the change
#   down  the latest release's $RELEASE_WATCH_FILE contains $RELEASE_WATCH_PATTERN (the alert)
# If GitHub can't be reached, nothing is pushed, so Kuma's missed heartbeat flags the broken check.
set -euo pipefail

repo=${RELEASE_WATCH_REPO:?}
baseline=${RELEASE_WATCH_BASELINE:?}
file=${RELEASE_WATCH_FILE:?}
pattern=${RELEASE_WATCH_PATTERN:?}
push_url=${RELEASE_WATCH_PUSH_URL:-}

log() { echo "$(date '+%F %T') $*"; }

push() {
    [[ -n $push_url ]] || return 0
    curl -fsS -m 10 -G "$push_url" --data-urlencode "status=$1" --data-urlencode "msg=$2" >/dev/null || log "WARN: push to monitor failed"
}

# Latest non-prerelease
if ! tag=$(curl -fsS -m 20 -H 'Accept: application/vnd.github+json' "https://api.github.com/repos/$repo/releases/latest" \
        | python3 -c 'import json,sys; print(json.load(sys.stdin)["tag_name"])' 2>/dev/null); then
    log "ERROR: couldn't read the latest release of $repo"
    exit 1
fi

if [[ $tag == "$baseline" ]]; then
    log "$repo: latest is still $tag"
    push up "latest is still $tag"
    exit 0
fi

if ! src=$(curl -fsS -m 20 "https://raw.githubusercontent.com/$repo/$tag/$file"); then
    log "ERROR: couldn't read $file at $tag"
    exit 1
fi

if grep -qF -- "$pattern" <<<"$src"; then
    log "$repo $tag has $pattern"
    push down "$repo $tag has $pattern"
else
    log "$repo $tag released, no $pattern yet"
    push up "$tag released, no $pattern yet"
fi
