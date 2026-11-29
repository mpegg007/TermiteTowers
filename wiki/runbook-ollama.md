<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: wiki/runbook-ollama.md % -->
<!-- %ccm_git_object_id: wiki/runbook-ollama.md@237 % -->
<!-- %ccm_git_commit_date: 2026-11-29 12:31:45 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: nov doc update % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
<!-- %git_commit_history: 2026-06-10 mpegg june bulk update -->
<!--
-->

# Runbook: Ollama (dev1)

## Install
- scripts/system/setup-ollama-dev1.sh (SERVICE_USER/GROUP supported; defaults `ollama:tt-ai-storage`)

## Start/Stop
- Start: `sudo systemctl start ollama-dev1`
- Stop: `sudo systemctl stop ollama-dev1`
- Enable on boot: `sudo systemctl enable ollama-dev1`
- Status/logs: `sudo systemctl status ollama-dev1 -l` and `journalctl -u ollama-dev1 -f`

## Ports
- HTTP API: 0.0.0.0:11434

## Paths
- Binary: `/usr/lib/ollama/bin/ollama` (via the `/usr/lib/ollama` symlink)
- Versions: `/usr/lib/ollama-<version>/` (one dir per installed version)
- WorkingDir/Home: /srv/dev1/ollama
- Models: /mnt/ai_storage/models/ollama (OLLAMA_MODELS)

## Notes
- Open WebUI and Lobe Chat use host.docker.internal:11434
- Service account: `ollama:tt-ai-storage` (shared storage group, GID 1006)

## Troubleshooting
- Permission errors: `sudo chown -R ollama:tt-ai-storage /mnt/ai_storage/models/ollama`
- Check connectivity: `curl http://localhost:11434/api/tags`


## Migrate the existing install (one-time)

The current install predates the versioned layout: the binary is `/usr/bin/ollama`
and its libs are a real directory at `/usr/lib/ollama/`. Repackage them into the
versioned layout once to confirm the symlink mechanism before the first upgrade
(no download required). `mv` is used because both paths live on the same
filesystem under `/usr/lib`.

1. Stop the service:

   ```bash
   sudo systemctl stop ollama-dev1
   ```

2. Get the current version and name the folder:

   ```bash
   /usr/bin/ollama -v          # e.g. "ollama version is 0.32.9"
   VER=0.32.9                  # set to whatever was reported
   ```

3. Move the existing binary and libs into the versioned layout:

   ```bash
   sudo mkdir -p "/usr/lib/ollama-${VER}/bin" "/usr/lib/ollama-${VER}/lib"
   sudo mv /usr/bin/ollama "/usr/lib/ollama-${VER}/bin/ollama"
   sudo mv /usr/lib/ollama "/usr/lib/ollama-${VER}/lib/ollama"
   ```

4. Create the `/usr/lib/ollama` symlink and verify it resolves:

   ```bash
   sudo ln -s "/usr/lib/ollama-${VER}" /usr/lib/ollama
   readlink -f /usr/lib/ollama
   /usr/lib/ollama/bin/ollama -v
   ```

5. Install the updated unit (`ExecStart` now uses the symlink) and restart:

   ```bash
   sudo install -m 0644 /home/mpegg-adm/source/TermiteTowers/infra/systemd/ollama-dev1.service /etc/systemd/system/
   sudo systemctl daemon-reload
   sudo systemctl start ollama-dev1
   systemctl status ollama-dev1 --no-pager
   curl http://localhost:11434/api/tags
   ```

6. Optional: put the `ollama` CLI back on PATH:

   ```bash
   sudo ln -sfn /usr/lib/ollama/bin/ollama /usr/local/bin/ollama
   ```

Once `curl http://localhost:11434/api/tags` returns the tag list, the versioned
layout is working; the next upgrade is just [extract + symlink swap](#upgrade).


## Upgrade

> **Do not run the official installer** (`curl -fsSL https://ollama.com/install.sh | sh`)
> on this host. It creates and enables its own `ollama.service`, which collides with
> `ollama-dev1` on port 11434. Upgrade the binary manually instead.

Each version is installed into its own dir (`/usr/lib/ollama-<version>/`) and the
active version is selected by the `/usr/lib/ollama` symlink. Models live in
`/mnt/ai_storage/models/ollama` and are not touched by an upgrade. The service runs
as `ollama:tt-ai-storage` (`User`/`Group` are set in `ollama-dev1.service`, with a
drop-in override at `/etc/systemd/system/ollama-dev1.service.d/override.conf`).

1. Record the current version:

   ```bash
   /usr/lib/ollama/bin/ollama -v
   ```

2. Stop the service:

   ```bash
   sudo systemctl stop ollama-dev1
   ```

3. Download the version you want and extract it into its own versioned dir
   (set `VER` to the release you want; use `ollama-linux-arm64` on ARM or the
   `-rocm` build on AMD GPUs):

   ```bash
   VER=0.33.0
   sudo curl -L "https://github.com/ollama/ollama/releases/download/v${VER}/ollama-linux-amd64.tar.zst" \
     -o "/tmp/ollama-${VER}.tar.zst"
   sudo mkdir -p "/usr/lib/ollama-${VER}"
   sudo tar --zstd -xf "/tmp/ollama-${VER}.tar.zst" -C "/usr/lib/ollama-${VER}"
   ```

   If `tar --zstd` is unavailable (older GNU tar), use:

   ```bash
   zstd -dc "/tmp/ollama-${VER}.tar.zst" | sudo tar -xf - -C "/usr/lib/ollama-${VER}"
   ```

   This produces `/usr/lib/ollama-${VER}/bin/ollama` and its libs under
   `/usr/lib/ollama-${VER}/lib/ollama/`.

4. Point the `/usr/lib/ollama` symlink at the new version (atomic swap) and
   verify it resolves:

   ```bash
   sudo ln -s "/usr/lib/ollama-${VER}" /usr/lib/ollama.new
   sudo mv -Tf /usr/lib/ollama.new /usr/lib/ollama
   readlink -f /usr/lib/ollama
   /usr/lib/ollama/bin/ollama -v
   ```

   Optional: keep the `ollama` CLI on PATH:

   ```bash
   sudo ln -sfn /usr/lib/ollama/bin/ollama /usr/local/bin/ollama
   ```

5. Start the service and confirm it is healthy:

   ```bash
   sudo systemctl start ollama-dev1
   systemctl status ollama-dev1 --no-pager
   curl http://localhost:11434/api/tags
   ```

6. Reinstall the systemd unit **only** if `infra/systemd/ollama-dev1.service`
   changed in the repo:

   ```bash
   sudo install -m 0644 /home/mpegg-adm/source/TermiteTowers/infra/systemd/ollama-dev1.service /etc/systemd/system/
   sudo systemctl daemon-reload
   sudo systemctl restart ollama-dev1
   ```

   The `User=`/`Group=` drop-in is separate, so the service account remains
   `ollama:tt-ai-storage`.

### Rollback

If the new version misbehaves, repoint the symlink at a previous version and
restart — no re-download or reinstall needed:

```bash
sudo ln -s /usr/lib/ollama-0.32.9 /usr/lib/ollama.new
sudo mv -Tf /usr/lib/ollama.new /usr/lib/ollama
sudo systemctl restart ollama-dev1
/usr/lib/ollama/bin/ollama -v
```

Keep old version dirs until you are confident in the new one; remove them when
no longer needed with `sudo rm -rf /usr/lib/ollama-<old-version>`.

### What not to do

- Do not edit `ExecStart` to `ollama start --config ...` — the correct command is
  `/usr/lib/ollama/bin/ollama serve`, and this setup uses environment variables
  (`OLLAMA_HOST`, `OLLAMA_MODELS`) in the unit, not a config file.
- Do not overwrite `/usr/lib/ollama-<version>` for a version that is currently
  selected — extract each release into its own dir so rollback stays possible.
- Do not `chown` `/srv/dev1/ollama` or the models dir to `ollama:ollama` — use
  `ollama:tt-ai-storage` (shared storage group), and models live in
  `/mnt/ai_storage/models/ollama`.
- Do not disable the service during the upgrade; a plain `stop`/`start` is enough.

## VRAM budget and compositor crashes

The 5060 Ti draws the desktop. All four connectors — `DP-1`, `DP-2`, `DP-3`,
`HDMI-A-1` — report `connected` on `card1` (`nvidia-drm`), while the `amdgpu`
iGPU has nothing attached. Model memory and framebuffer memory therefore come
out of one 15.5 GiB budget, and there is no isolation between them.

### The symptom

The GNOME Wayland compositor is SIGKILLed, the session collapses to the GDM
greeter, and the kernel logs an `NVRM: VM: invalid mmap` burst. Observed twice:

| When | Preceding CUDA activity |
|---|---|
| 2026-11-14 18:10:35 | 32,256 → 34,304-token prompt processing, ~860 tok/s |
| 2026-11-28 08:09:00 | model loaded 08:03:40, evicted ~08:08:41 (5 min keep-alive), killed 19 s later |

```
gnome-shell: (EE) failed to read Wayland events: Broken pipe
systemd[..]: org.gnome.Shell@wayland.service: Main process exited, code=killed, status=9/KILL
kernel: NVRM: VM: invalid mmap      # x36
```

A SIGKILL is uncatchable and leaves no core, and the session runs with
`Max core file size 0`, so there is never an artifact in `/var/crash`. Do not go
looking for a core dump — none can exist. Confirm the pattern instead:

```bash
journalctl -b 0 -g "status=9/KILL" --no-pager
journalctl -t tt-gpu-vram | grep -B60 "NVRM: VM: invalid mmap"
```

This is **not** a reboot: `who -b`, `uptime -s` and `journalctl --list-boots`
are unchanged across it, which is how the two were originally conflated. A
second false positive is Pi-hole "blocking was off" — that is
`FTLCONF_dns_blocking_active: 'false'` in `infra/docker/pihole-dev1.yml`, set
since 2026-11-15, and survives no restart because it never needed one.

### The budget

`OLLAMA_CONTEXT_LENGTH` is the risk knob, because the KV cache scales with it:
~160 MiB per 1 K tokens for an 8.65 GiB model. At the old value of 64000 that is
~10 GiB of KV alone, on top of a 7.5 GiB model. llama.cpp says so itself:

```
CUDA0 (RTX 5060 Ti) | 15839 = 14362 + (9031 = 7487 + 1280 + 264) + (-7554)
```

The limits live in `infra/systemd/ollama-dev1.service.d/20-memory.conf`:

| Variable | Value | Why |
|---|---|---|
| `OLLAMA_CONTEXT_LENGTH` | `16384` | Caps KV near 2.5 GiB |
| `OLLAMA_GPU_OVERHEAD` | `2147483648` (2 GiB) | Reserve for framebuffers, browsers, ComfyUI. **Bytes** — a `2G` suffix is rejected, and an unparsable value refuses to start |
| `OLLAMA_MAX_LOADED_MODELS` | `1` | Two 7.5 GiB models cannot coexist with the desktop |
| `OLLAMA_NUM_PARALLEL` | `1` | Stops concurrency multiplying the KV cache |
| `OLLAMA_KEEP_ALIVE` | `5m` | States the eviction timing explicitly |
| `OLLAMA_LOG_LEVEL` | `info` | `warn` hid load/eviction, the exact window that matters |

Install or change them (drop-ins are linked, not copied, so the repo stays the
single source):

```bash
sudo ln -sf /srv/dev1/systemd/ollama-dev1.service.d/10-logging.conf \
            /etc/systemd/system/ollama-dev1.service.d/10-logging.conf
sudo ln -sf /srv/dev1/systemd/ollama-dev1.service.d/20-memory.conf \
            /etc/systemd/system/ollama-dev1.service.d/20-memory.conf
sudo ln -sf /srv/dev1/systemd/ollama-dev1.service.d/override.conf \
            /etc/systemd/system/ollama-dev1.service.d/override.conf
sudo systemctl daemon-reload
sudo systemctl restart ollama-dev1
```

Verify the values took effect and that a load leaves headroom:

```bash
systemctl show ollama-dev1 -p Environment | tr ' ' '\n' | grep OLLAMA_
journalctl -u ollama-dev1 --since "-5 min" | grep -E "gpu memory|KV buffer|model buffer"
```

Read `available` in the `gpu memory` line, not the `unaccounted` field:

```
gpu memory available="11.8 GiB" free="14.3 GiB" minimum="457.0 MiB" overhead="2.0 GiB"
```

`available` is *free minus the configured overhead* — what Ollama is willing to
claim — and it must exceed model + KV + compute. Measured 2026-11-28 with
`Ministral-3-14B-Instruct` (8.46 GiB on disk):

| | buffers requested | `available` | `nvidia-smi` with model resident |
|---|---|---|---|
| 8192 ctx, overhead 0 (the crash era) | 9031 MiB | 13.6 GiB | desktop left ~2 GiB |
| 16384 ctx, overhead 2 GiB (now) | 10187 MiB | 11.8 GiB | 12,327 of 16,311 MiB → **~4.0 GiB free** |

Ignore the negative `unaccounted` value in `common_memory_breakdown_print`
(`-7554` before, `-8942` after). It is negative in a healthy load too — it is an
artefact of how the breakdown subtracts from total, **not** a fit test. Judge
fitness on `available` versus the buffer sum, and confirm against `nvidia-smi`.

### Rollback

```bash
sudo rm /etc/systemd/system/ollama-dev1.service.d/20-memory.conf
sudo systemctl daemon-reload && sudo systemctl restart ollama-dev1
```

That restores no VRAM reserve and no context ceiling, i.e. it re-arms the crash.
Prefer lowering `OLLAMA_CONTEXT_LENGTH` to `8192` over removing the file.

### Related

- `tt-gpu-vram-sampler.service` records `memory.used` every 5 s to journald
  under the syslog identifier `tt-gpu-vram`, so the next event has a curve.
  Read it with `journalctl -t tt-gpu-vram`.
- The durable isolation fix is to drive the displays from the `amdgpu` iGPU and
  leave the 5060 Ti to CUDA. That is a cabling change, not a config one.
- Wayland → Xorg (`WaylandEnable=false` in `/etc/gdm3/custom.conf`) changes the
  failure mode but is a diagnostic, not a fix.

