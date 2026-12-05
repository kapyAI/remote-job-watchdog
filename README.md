# remote-job-watchdog

A cron-polled watchdog for long-running jobs on a remote box (GPU machine,
second workstation, a cloud VM you wake with WOL). Designed for jobs that take
hours and must survive the death of whatever launched them.

## The contract

The remote job maintains a `STATUS` file:

| first token | meaning |
|---|---|
| `RUNNING <stage>` | alive — the file's mtime is the heartbeat |
| `RESULT: ...` | finished; final line the driver writes |
| `FAILED <reason>` | dead — alert once, never relaunch |

The watchdog polls from cron and is **silent while healthy**:

- `RESULT:` → rsyncs an explicit artifact list back, verifies every file is
  non-empty, runs an optional post-hook, alerts once, removes its own cron
  entry.
- `FAILED` or heartbeat older than `STALL_H` hours → **one** alert, keeps
  polling, never relaunches the job (a watchdog that restarts your job is a
  second job).
- SSH blips → silent, retried next beat.

## Configure

```bash
export JOB=sv-run
export RSYNC_SRC=user@host:/home/user/work/sv-run/
export ARTIFACTS="out.vcf.gz out.vcf.gz.tbi STATUS"
export LOCAL_DIR=$HOME/results/sv-run
export STALL_H=12
export NOTIFY_CMD='printf "%%s\n" | mail -s watchdog you@example.com'
remote-job-watchdog.sh
```

Cron it every 10–30 minutes; `CRON_ID` (optional) is grepped out of your
crontab on success so the watchdog cleans itself up.

## Why

State machines for remote jobs usually fail in one of three ways: they poll
interactively and die with the session, they spam on every beat, or they
"helpfully" relaunch a failed job and double-spend your GPU-hours. This design
externalizes the job's state to one file, makes alerts one-shot with
re-arming, and keeps relaunch strictly human.

MIT
