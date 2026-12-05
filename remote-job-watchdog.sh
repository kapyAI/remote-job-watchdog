#!/usr/bin/env bash
# remote-job-watchdog.sh — cron-polled watchdog for long jobs running on a remote box.
#
# Contract with the remote job: it maintains a STATUS file whose first token is
#   RUNNING [stage]   — alive; mtime of STATUS is the heartbeat
#   RESULT: ...       — finished successfully (final line the driver writes)
#   FAILED [reason]   — dead; the watchdog alerts once and never relaunches
#
# On RESULT: copy back an explicit artifact list (rsync), verify every copied
# file is non-empty, run an optional post-hook, alert once, self-remove the
# cron entry. On FAILED or a heartbeat older than STALL_H hours: ONE alert, keep
# polling. Silent while healthy — a watchdog that chats is a watchdog that gets
# muted.
#
# Configure by exporting the vars below (or editing the defaults) and running
# from cron every N minutes. Alerts go through NOTIFY_CMD (printf-able string;
# %s receives the message) — point it at Telegram, Slack, mail, whatever.
set -u

JOB="${JOB:?JOB=<name>}"
JOB_HOME="${JOB_HOME:-$HOME/.watchdogs/$JOB}"
STATE_DIR="$JOB_HOME/.watchdog-$JOB"
DONE_ONCE="$STATE_DIR.done"; ALERT_ONCE="$STATE_DIR.alerted"

RSYNC_SRC="${RSYNC_SRC:?RSYNC_SRC=user@host:/path/to/jobdir/}"
ARTIFACTS="${ARTIFACTS:?ARTIFACTS=relative/file1 relative/file2 ...}"
LOCAL_DIR="${LOCAL_DIR:?LOCAL_DIR=/path/to/local/results}"
STATUS_REL="${STATUS_REL:-STATUS}"
STALL_H="${STALL_H:-12}"
CRON_ID="${CRON_ID:-}"                      # optional: removed on DONE
NOTIFY_CMD="${NOTIFY_CMD:-echo %s}"
POST_HOOK="${POST_HOOK:-}"                  # optional: runs after verified copy-back
REMOTE="${REMOTE:-ssh -o ConnectTimeout=10}"

mkdir -p "$STATE_DIR"
[ -f "$DONE_ONCE" ] && exit 0
notify(){ printf '%s\n' "$1"; printf "$NOTIFY_CMD" "$1" >/dev/null 2>&1 || true; }

ST=$($REMOTE "$RSYNC_SRC$STATUS_REL" 2>/dev/null | head -1) || exit 0  # ssh blip: silent
case "$ST" in
  RESULT*)
    mkdir -p "$LOCAL_DIR"
    srcs=""; for a in $ARTIFACTS; do srcs="$srcs $RSYNC_SRC$a"; done
    # shellcheck disable=SC2086
    rsync -a --timeout=300 $srcs "$LOCAL_DIR/" 2>>"$STATE_DIR.rsync.log"
    rc=$?
    bad=0; n=0
    for a in $ARTIFACTS; do
      f="$LOCAL_DIR/$(basename "$a")"
      [ -s "$f" ] && n=$((n+1)) || bad=1
    done
    if [ $rc -ne 0 ] || [ $bad -ne 0 ]; then
      notify "$JOB: copyback FAILED rc=$rc files=$n/$(( $(echo "$ARTIFACTS" | wc -w) )) — see $STATE_DIR.rsync.log"
      exit 0
    fi
    [ -z "$POST_HOOK" ] || { bash -c "$POST_HOOK" || notify "$JOB: post-hook failed"; }
    notify "$JOB DONE: $ST — $n artifacts verified in $LOCAL_DIR"
    : > "$DONE_ONCE"
    [ -n "$CRON_ID" ] && { crontab -l 2>/dev/null | grep -v "$CRON_ID" | crontab -; } || true
    exit 0;;
  FAILED*)
    if [ ! -f "$ALERT_ONCE" ]; then
      notify "$JOB FAILED: $ST — triage needed (watchdog will not relaunch)"
      : > "$ALERT_ONCE"
    fi; exit 0;;
  RUNNING*)
    AT=$($REMOTE "stat -c %Y $RSYNC_SRC$STATUS_REL" 2>/dev/null)
    if [ -n "${AT:-}" ] && [ $(( $(date +%s) - AT )) -gt $((STALL_H*3600)) ]; then
      if [ ! -f "$ALERT_ONCE" ]; then
        notify "$JOB STALLED >${STALL_H}h at: $ST — triage needed"
        : > "$ALERT_ONCE"
      fi
    else
      rm -f "$ALERT_ONCE"   # recovered: re-arm the alert
    fi; exit 0;;
  "") exit 0;;
esac
