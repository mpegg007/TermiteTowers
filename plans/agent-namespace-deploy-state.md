<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: plans/agent-namespace-deploy-state.md % -->
<!-- %ccm_git_object_id: plans/agent-namespace-deploy-state.md@237 % -->
<!-- %ccm_git_commit_date: 2026-11-29 12:31:45 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: nov doc update % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
# Superseded

This note answered the wrong question and is kept only so links do not break.

It analysed *where* to keep a `.deployed-manifest` baseline. There should be no baseline:
the deploy backs up what `rsync` reports it is about to delete or overwrite on the local
disk, which needs no recorded state at all.

See [`plans/deploy-backup-by-rsync-diff.md`](deploy-backup-by-rsync-diff.md).

Still worth keeping from this file, because it is measured rather than argued:

- `/srv/dev1` is `drwxr-xr-x mpegg-adm:tt-docker`, `/srv/prd` is `drwxr-xr-x root:root`,
  and both have empty ACLs, so `tt-deploy` (uid 2006, groups `{tt-deploy}`) cannot write
  either. That is why the third guard in
  [`deploy-dev1.yml`](../.github/workflows/deploy-dev1.yml:90) fails while
  `/srv/dev1/tt` (owned `tt-deploy`) passes the first two.
- No tier has ever written a record: no `.deployed-manifest` in `/srv/dev1` or `/srv/prd`,
  and no `archive/` directory in either.
