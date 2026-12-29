#!/usr/bin/env bash
# Managed by homelab-ansible (playbooks/db-backup.yml)
#
# Backs up every running container labeled for backup into
# $DB_BACKUP_DEST/<host>/<YYYY-MM-DD>/ on the NAS, keeping the newest $DB_BACKUP_KEEP days.
#
#   homelab.backup.postgres=true                   pg_dumpall as the container's $POSTGRES_USER
#   homelab.backup.mysql=true                      mariadb-dump of all databases as root ($MARIADB_ROOT_PASSWORD)
#   homelab.backup.sqlite=/app/data/a.db,/b.db     sqlite3 .backup of each path (paths inside the container)
#   homelab.backup.files=/config/uploads,/data     tar of each directory (paths inside the container)
#   homelab.backup.latest=/backups                 tar of the newest dated dump (YYYY-MM-DD_HH-MM-SS) an app wrote
#                                                  there itself; it must hold a COMPLETE file and be under 26 h old
#
# SQLite and file paths must be on a bind mount or volume; they're read from the host side. The
# online .backup API is safe while the app is writing, so nothing is stopped.
set -euo pipefail

nas=/mnt/nas
dest_root=${DB_BACKUP_DEST:-/mnt/nas/backups/db}
keep=${DB_BACKUP_KEEP:-14}
push_url=${DB_BACKUP_PUSH_URL:-}
host=$(hostname -s)
dest="$dest_root/$host/$(date +%F)"
failed=0
count=0

log() { echo "$(date '+%F %T') $*"; }

# Container path -> host path, via the longest mount destination that contains it; empty if none
host_path() {
    docker inspect -f '{{json .Mounts}}' "$1" | jq -r --arg p "$2" '
        [.[] | select(.Destination as $d | $p == $d or ($p | startswith($d + "/")))]
        | max_by(.Destination | length)
        | if . == null then "" else .Source + $p[(.Destination | length):] end'
}

# Comma-separated paths from a label
label_paths() {
    local -n out=$3
    IFS=, read -ra out <<<"$(docker inspect -f "{{index .Config.Labels \"$2\"}}" "$1")"
}

# Newest dated dump folder in a directory; fails with a reason if it's missing, unfinished or old
latest_dump() {
    local d
    d=$(find "$1" -mindepth 1 -maxdepth 1 -type d -name '????-??-??_??-??-??' | sort | tail -n 1)
    [[ -n $d ]] || { echo "no dated dump in $1"; return 1; }
    [[ -f $d/COMPLETE ]] || { echo "$(basename "$d") is not complete"; return 1; }
    [[ -n $(find "$d/COMPLETE" -mmin -1560) ]] || { echo "$(basename "$d") is over 26 h old"; return 1; }
    echo "$d"
}

push() {
    [[ -n $push_url ]] || return 0
    curl -fsS -m 10 -G "$push_url" --data-urlencode "status=$1" --data-urlencode "msg=$2" >/dev/null || log "WARN: push to monitor failed"
}

# Touching the share mounts it if the automount is armed; then refuse to write into the
# bare mount point on local disk.
ls "$nas" >/dev/null 2>&1 || true
if ! mountpoint -q "$nas"; then
    log "ERROR: $nas is not mounted"
    push down "$nas not mounted"
    exit 1
fi

work=$(mktemp -d /var/tmp/db-backup.XXXXXX)
trap 'rm -rf "$work"' EXIT
# sqlite3 runs as each database's owner (see below), so it needs to create files here
chmod 0733 "$work"
mkdir "$work/mnt"
mkdir -p "$dest"

log "start -> $dest"

for c in $(docker ps --filter label=homelab.backup.postgres=true --format '{{.Names}}'); do
    out="$work/$c.sql.gz"
    if docker exec "$c" sh -c 'pg_dumpall -U "$POSTGRES_USER"' | gzip >"$out" &&
        zcat "$out" | tail -n 3 | grep -q 'PostgreSQL database cluster dump complete' &&
        cp "$out" "$dest/"; then
        log "ok   $c ($(du -h "$out" | cut -f1))"
        count=$((count + 1))
    else
        log "FAIL $c: pg_dumpall"
        failed=1
    fi
done

for c in $(docker ps --filter label=homelab.backup.mysql=true --format '{{.Names}}'); do
    out="$work/$c.sql.gz"
    # MYSQL_PWD keeps the password off the command line
    if docker exec "$c" sh -c 'MYSQL_PWD="$MARIADB_ROOT_PASSWORD" exec mariadb-dump -uroot --all-databases --single-transaction --routines --events' |
        gzip >"$out" &&
        zcat "$out" | tail -n 1 | grep -q '^-- Dump completed' &&
        cp "$out" "$dest/"; then
        log "ok   $c ($(du -h "$out" | cut -f1))"
        count=$((count + 1))
    else
        log "FAIL $c: mariadb-dump"
        failed=1
    fi
done

for c in $(docker ps --filter label=homelab.backup.sqlite --format '{{.Names}}'); do
    label_paths "$c" homelab.backup.sqlite paths
    for p in "${paths[@]}"; do
        src=$(host_path "$c" "$p")
        if [[ -z $src || ! -f $src ]]; then
            log "FAIL $c: $p is not a file on a mount"
            failed=1
            continue
        fi
        tmp="$work/$c.$(basename "$p")"
        # Run as the file's owner: if sqlite3 has to create the -wal/-shm files, root-owned
        # ones would lock the app out of its own database. The owner can't traverse
        # /var/lib/docker to reach a volume, so the database's directory is bind-mounted at
        # $work/mnt in a private mount namespace and opened from there. .timeout makes sqlite3
        # wait up to 10 s for an app's write lock instead of failing at once with "database is
        # locked" (authelia, 2026-11-29).
        # -readonly: when Home Assistant's own backup has read its database file, its locks on it
        # are gone, and a writable sqlite3 then deletes the live -wal on exit. New data went to a
        # deleted file, and later backups missed it (2026-12-29).
        if unshare -m --propagation private sh -c '
            mount --bind "$1" "$2" &&
                exec setpriv --reuid="$3" --regid="$4" --clear-groups sqlite3 -readonly "$2/$5" ".timeout 10000" ".backup $6"' \
            _ "$(dirname "$src")" "$work/mnt" "$(stat -c %u "$src")" "$(stat -c %g "$src")" \
            "$(basename "$src")" "$tmp" &&
            [[ $(sqlite3 "$tmp" 'PRAGMA quick_check') == ok ]] &&
            gzip "$tmp" && cp "$tmp.gz" "$dest/"; then
            log "ok   $c $p ($(du -h "$tmp.gz" | cut -f1))"
            count=$((count + 1))
        else
            log "FAIL $c: $p"
            failed=1
        fi
    done
done

for c in $(docker ps --filter label=homelab.backup.files --format '{{.Names}}'); do
    label_paths "$c" homelab.backup.files paths
    for p in "${paths[@]}"; do
        src=$(host_path "$c" "$p")
        if [[ -z $src || ! -d $src ]]; then
            log "FAIL $c: $p is not a directory on a mount"
            failed=1
            continue
        fi
        out="$work/$c.$(basename "$p").tar.gz"
        # Archive paths are relative to the directory's parent, e.g. uploads/images/...
        if tar -czf "$out" -C "$(dirname "$src")" "$(basename "$src")" && cp "$out" "$dest/"; then
            log "ok   $c $p ($(du -h "$out" | cut -f1))"
            count=$((count + 1))
        else
            log "FAIL $c: $p"
            failed=1
        fi
    done
done

for c in $(docker ps --filter label=homelab.backup.latest --format '{{.Names}}'); do
    label_paths "$c" homelab.backup.latest paths
    for p in "${paths[@]}"; do
        src=$(host_path "$c" "$p")
        if [[ -z $src || ! -d $src ]]; then
            log "FAIL $c: $p is not a directory on a mount"
            failed=1
            continue
        fi
        if ! dump=$(latest_dump "$src"); then
            log "FAIL $c $p: $dump"
            failed=1
            continue
        fi
        out="$work/$c.$(basename "$p").tar.gz"
        # The archive holds the dated folder itself, e.g. 2026-12-22_00-15-00/Stack.gz
        if tar -czf "$out" -C "$src" "$(basename "$dump")" && cp "$out" "$dest/"; then
            log "ok   $c $p/$(basename "$dump") ($(du -h "$out" | cut -f1))"
            count=$((count + 1))
        else
            log "FAIL $c: $p"
            failed=1
        fi
    done
done

# Keep the newest $keep day directories
find "$dest_root/$host" -mindepth 1 -maxdepth 1 -type d -name '????-??-??' | sort | head -n "-$keep" |
    while read -r old; do
        rm -rf -- "$old" && log "pruned $old"
    done

if ((failed)); then
    log "done with failures ($count ok)"
    push down "failures, $count ok"
    exit 1
fi
log "done ($count ok)"
push up "$count ok"
