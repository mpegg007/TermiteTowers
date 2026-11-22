#!/usr/bin/env bash
# TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  %
#  %ccm_git_repo: TermiteTowers %
#  %ccm_git_branch: dev1 %
#  %ccm_git_object_id: scripts/deploy-prometheus.sh@224 %
#  %ccm_git_author: mpegg %
#  %ccm_git_author_email: mpegg@hotmail.com %
#  %ccm_git_blob_sha: 56957f5cd3d354ab3f85a9982a910e0cf349997f %
#  %ccm_git_commit_id: 738b3a51e1daabdb0db5ece1c8d28dd36494df86 %
#  %ccm_git_commit_count: 224 %
#  %ccm_git_commit_date: 2026-11-15 15:42:53 -0500 %
#  %ccm_git_commit_author: mpegg %
#  %ccm_git_commit_email: mpegg@hotmail.com %
#  %ccm_git_commit_message: sunday commits %
#  %ccm_git_modify_date: 2026-11-15 15:42:54 %
#  %ccm_git_file_last_modified: 2026-11-15 15:40:49 %
#  %ccm_git_file_name: deploy-prometheus.sh %
#  %ccm_git_path: scripts/deploy-prometheus.sh %
#  %ccm_git_language_mode: shellscript %
#  %ccm_git_file_type: text/x-shellscript %
#  %ccm_git_file_encoding: utf-8 %
#  %ccm_git_file_eol: LF %
#  %ccm_git_exec: yes %
#  %ccm_git_size: 10224 %
#  TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  %  
# TermiteTowers — validate, deploy and verify the Prometheus stack (dev1).
#
# WHY THIS EXISTS
#   Eight files told the reader to run this script and it was not in the tree:
#   scripts/prometheus-install.sh step 8/8, wiki/runbook-prometheus.md, the
#   compose comments, infra/docker/prometheus/prometheus.yml and both
#   README.md files. So the install stopped one step short and the running
#   container kept the older host-mounted config from the heredoc era.
#
#   That is the whole reason this stack looked useless: the loaded config had
#   job_name "node-exporter" pointing at localhost:9100 (which resolves to
#   Prometheus itself inside the container) and no rule_files at all, so 0 of
#   the repo's rules were ever loaded and no host or container metric was ever
#   collected.
#
# WHAT IT DOES
#   1. validates with promtool (which also walks rule_files, so the rules are
#      covered by the same check)
#   2. detects whether the container is actually mounting the repo config dir.
#      If it is not, /-/reload cannot help — the file it reloads is the wrong
#      file — so the container is recreated instead
#   3. otherwise POSTs /-/reload, which does not drop the TSDB
#   4. reports every scraped target and how many rules are loaded, and names
#      the documented fix for each target that is down
#
# USAGE
#   scripts/deploy-prometheus.sh            validate, deploy, report
#   scripts/deploy-prometheus.sh check      validate only; changes nothing
#   scripts/deploy-prometheus.sh verify     report only; exit non-zero if any
#                                           non-prometheus target is down
#
# EXIT
#   0  ok
#   2  preflight failed (docker, compose file, config dir)
#   3  promtool rejected the config
#   4  reload or recreate failed, or the API never became healthy
#   5  a target is down and mode was verify
#
# No sudo required: docker group membership is enough. Enabling Docker engine
# metrics is the one step that needs root and a Docker restart, so it stays
# opt-in in scripts/prometheus-install.sh --restart-docker.

set -Eeuo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CFG_DIR="${REPO}/infra/docker/prometheus"
COMPOSE="${REPO}/infra/docker/prometheus-dev1.yml"
CONTAINER=prometheus-dev1
PROM_URL="${PROM_URL:-http://127.0.0.1:3720}"
PROM_IMAGE="${PROM_IMAGE:-prom/prometheus:latest}"
# Must match the destination in infra/docker/prometheus-dev1.yml. promtool is
# given the same path the config itself uses, so rule_files resolve.
MOUNT_DEST=/etc/prometheus
MODE=deploy

case "${1:-}" in
    "")        MODE=deploy ;;
    check)     MODE=check ;;
    verify)    MODE=verify ;;
    -h|--help) sed -n '2,45p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)         printf 'unknown argument: %s (try --help)\n' "$1" >&2; exit 2 ;;
esac

say()  { printf '\n==> %s\n' "$*"; }
note() { printf '    %s\n' "$*"; }
die()  { printf 'error: %s\n' "$*" >&2; exit "${2:-2}"; }

# ------------------------------------------------------------------ preflight
command -v docker >/dev/null || die "docker not found"
docker info >/dev/null 2>&1 || die "cannot talk to the Docker daemon"
[ -f "$COMPOSE" ]      || die "missing ${COMPOSE}"
[ -f "${CFG_DIR}/prometheus.yml" ] || die "missing ${CFG_DIR}/prometheus.yml"
command -v curl >/dev/null || die "curl not found"
command -v python3 >/dev/null || die "python3 not found"

# -------------------------------------------------------------------- validate
say "validate (promtool, which also checks rule_files)"
if ! promtool_out="$(
    docker run --rm \
        -v "${CFG_DIR}:${MOUNT_DEST}:ro" \
        --entrypoint promtool "$PROM_IMAGE" \
        check config "${MOUNT_DEST}/prometheus.yml" 2>&1
)"; then
    printf '%s\n' "$promtool_out" >&2
    die "promtool rejected the configuration" 3
fi
# promtool prints one "SUCCESS: N rules found" line per rule file; total them so
# a silently emptied rule file is visible rather than merely valid.
rules_total="$(printf '%s\n' "$promtool_out" \
    | sed -n 's/.*SUCCESS: \([0-9]\+\) rules* found.*/\1/p' \
    | awk '{s+=$1} END {print s+0}')"
note "config and rules valid, ${rules_total} rules parsed"

if [ "$MODE" = check ]; then
    say "check only — nothing changed"
    exit 0
fi

# ------------------------------------------------- what config is it really on
# The loaded config is only as good as the mount behind it. A container created
# from an older compose file mounts the host path instead of the repo, and in
# that state /-/reload reloads the stale file and looks like a no-op.
mount_state() {
    docker inspect "$CONTAINER" --format '{{json .Mounts}}' 2>/dev/null \
        | python3 -c 'import json,sys
try:
    mounts = json.load(sys.stdin)
except Exception:
    sys.exit(0)
for m in mounts:
    if m.get("Destination") == "/etc/prometheus":
        print(m.get("Source"), str(m.get("RW")).lower())
        break' 2>/dev/null || true
}

want_src="$(cd "$CFG_DIR" && pwd -P)"

if [ "$MODE" = verify ]; then
    action=report
elif ! docker inspect "$CONTAINER" >/dev/null 2>&1; then
    action=create
else
    read -r have_src have_rw <<EOF
$(mount_state)
EOF
    if [ "${have_src:-}" != "$want_src" ] || [ "${have_rw:-}" = true ]; then
        action=recreate
    else
        action=reload
    fi
fi

# ---------------------------------------------------------------------- deploy
case "$action" in
    create)
        say "container absent — creating from ${COMPOSE}"
        docker compose -f "$COMPOSE" up -d || die "compose up failed" 4
        ;;
    recreate)
        say "config mount is wrong — recreating the container"
        note "mounted:  ${have_src:-<none>} (rw=${have_rw:-?})"
        note "expected: ${want_src} (ro)"
        note "a reload cannot fix this: it would reload the wrong file"
        docker compose -f "$COMPOSE" up -d --force-recreate || die "compose up failed" 4
        ;;
    reload)
        say "config mount is correct — reloading (TSDB is preserved)"
        # Bounded like the health poll below: an accepted-then-stalled
        # connection would otherwise hang the whole deploy here.
        curl -fsS -m 10 -X POST "${PROM_URL}/-/reload" >/dev/null \
            || die "reload failed; is --web.enable-lifecycle in the command?" 4
        ;;
    report)
        ;;
esac

if [ "$action" != report ]; then
    say "waiting for the API"
    ready=0
    for _ in $(seq 1 60); do
        if curl -fsS -m 2 "${PROM_URL}/-/healthy" >/dev/null 2>&1; then ready=1; break; fi
        sleep 1
    done
    [ "$ready" -eq 1 ] || die "${PROM_URL} did not become healthy" 4
    note "healthy"
fi

# ---------------------------------------------------------------------- report
# A target created seconds ago does not appear in the API until its first
# scrape, which is one scrape_interval away. Reporting "no targets" during that
# window would look like a failure it is not, so wait for the list to populate.
if [ "$action" != report ]; then
    for _ in $(seq 1 20); do
        seen="$(curl -s -m 5 "${PROM_URL}/api/v1/targets?state=any" \
            | python3 -c 'import json,sys
print(len(json.load(sys.stdin)["data"]["activeTargets"]))' 2>/dev/null || echo 0)"
        [ "${seen:-0}" -gt 0 ] && break
        sleep 1
    done
fi

say "scrape targets"
down_file="$(mktemp)"
trap 'rm -f "$down_file"' EXIT
targets_rc=0
curl -s -m 5 "${PROM_URL}/api/v1/targets?state=any" | python3 -c 'import json,sys
doc = json.load(sys.stdin)
rows = []
for t in doc["data"]["activeTargets"]:
    labels = t.get("labels", {})
    rows.append((
        labels.get("job", "?"),
        labels.get("instance", "?"),
        t.get("health", "?"),
        (t.get("lastError") or "").strip(),
    ))
if not rows:
    print("  no targets")
    open(sys.argv[1], "w").write("")
    sys.exit(1)
w = max(len(r[0]) for r in rows)
for job, inst, health, err in sorted(rows):
    print(f"  {job:<{w}}  {inst:<20}  {health:<8}" + (f"  {err}" if err else ""))
down = [r for r in rows if r[2] != "up"]
# The caller needs to know WHICH jobs are down so it prints only the relevant
# remediation, not a menu of every possible cause.
open(sys.argv[1], "w").write(",".join(sorted({r[0] for r in down})))
sys.exit(1 if down else 0)
' "$down_file" || targets_rc=$?

say "loaded rules"
curl -s -m 5 "${PROM_URL}/api/v1/rules?type=alert" | python3 -c 'import json,sys
groups = json.load(sys.stdin)["data"]["groups"]
if not groups:
    print("  0 rule groups loaded - no alert in the repo can fire")
    sys.exit(1)
total = sum(len(g.get("rules", [])) for g in groups)
for g in sorted(groups, key=lambda x: x.get("name", "")):
    print("  %-16s %d rules" % (g.get("name", "?"), len(g.get("rules", []))))
print("  %-16s %d rules in %d groups" % ("TOTAL", total, len(groups)))
sys.exit(0)
' || note "rules endpoint returned nothing usable"

# ------------------------------------------------------- why a target is down
if [ "$targets_rc" -ne 0 ]; then
    down_jobs=",$(cat "$down_file" 2>/dev/null),"
    say "targets are down — each one is a documented fix, not a mystery"
    case "$down_jobs" in
        *,node,*)
            note "job=node down   -> node-exporter-dev1 is not running or not on the net:"
            note "                   docker compose -f ${REPO}/infra/docker/node-exporter-dev1.yml up -d"
            note "                   (also needs /mnt/ai_storage/prometheus/textfile to exist)"
            note "                   while node is down, every filesystem, memory and"
            note "                   systemd rule is blind."
            ;;
    esac
    case "$down_jobs" in
        *,docker,*)
            note "job=docker down -> metrics-addr is absent from /etc/docker/daemon.json:"
            note "                   sudo scripts/prometheus-install.sh --restart-docker"
            note "                   (bounces every container on the host, so it is opt-in)"
            note "                   while docker is down, every container rule is blind."
            ;;
    esac
fi

say "done"
note "https://prometheus.termitetowers.ca (auth_basic) — or ${PROM_URL} on the host"

if [ "$MODE" = verify ] && [ "$targets_rc" -ne 0 ]; then
    exit 5
fi
exit 0
