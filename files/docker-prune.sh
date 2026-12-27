#!/bin/bash
# Weekly Docker cleanup. Managed by homelab-ansible (playbooks/docker-prune.yml).
#
# Removes stopped containers, unused networks, untagged images, build cache and unused *unnamed* volumes.
# Named volumes are only listed: one can be real data left behind by a renamed stack.
set -uo pipefail

status=0
echo "=== $(date '+%Y-%m-%d %H:%M:%S %Z') docker-prune on $(hostname)"

docker system prune -f || status=1

# Never add -a/--all here: it would delete unused named volumes too
docker volume prune -f || status=1

if unused=$(docker volume ls -q --filter dangling=true); then
    if [ -n "$unused" ]; then
        echo "Unused named volumes, kept (check what's in them, then docker volume rm):"
        while IFS= read -r v; do echo "  $v"; done <<<"$unused"
    else
        echo "No unused named volumes."
    fi
else
    status=1
fi

echo "=== done, status $status"
exit "$status"
