<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_start:  % -->
<!-- %ccm_git_repo: TermiteTowers % -->
<!-- %ccm_git_branch: dev1 % -->
<!-- %ccm_git_path: docs/status/promotion-manifest-handoff.md % -->
<!-- %ccm_git_object_id: docs/status/promotion-manifest-handoff.md@237 % -->
<!-- %ccm_git_commit_date: 2026-11-29 12:31:45 -0500 % -->
<!-- %ccm_git_commit_author: mpegg % -->
<!-- %ccm_git_commit_message: nov doc update % -->
<!-- TermiteTowers Continuous Code Management Header TEMPLATE --- %ccm_git_header_end:  % -->
# Promotion manifest — parked 2026-11-09 21:00Z

**Status:** parked mid-design by request. Nothing implemented, **nothing committed** — every
change below is working-tree only.

**Resume at:** "Open — resume here". The field list is the blocker.

**Design home:** [`docs/design/promotion-model.md`](../design/promotion-model.md) §4.5 and §4.6.

## How the thread started

The question was: the promote engine lives inside TermiteTowers, so what happens when AnalAcres
code needs promoting? That exposed a lost design — the manifest was meant to promote **across**
repositories, carry change metadata plus deploy history and status, and live in **its own repo
with its own runner**, so that code-push rights cannot forge an approval.

## Settled

| # | decision | why it survived |
|---|---|---|
| S1 | Cross-repo promotion is the design, not a later option | the per-entry pin already exists (D5); one `--repo-root` cannot express it. Written into §4.5/§4.6 and D21 |
| S2 | The manifest lives in its own repo, not in the app repo | an approval must not be writable by whoever can push a tier branch. This is the entire reason for a separate repo |
| S3 | Policy moves with it — `deny.txt`, `privileged.txt` in the promote repo, per app | a contributor must not be able to relax the rule governing their own promotion. **This supersedes the ownership table in §4.5, which still says target app repo** |
| S4 | One Markdown file per promotion, not a package plus a record | readability was an explicit requirement; the machine block sits in front matter and the same file carries deploy history and status |
| S5 | Tier folders and per-tier branches dropped | GitHub Free private repos have no branch permissions, so neither bought enforcement. One file has one `to:` line, so cross-tier fan-out is structurally impossible for free |
| S6 | The selection grammar is unchanged | the `.pkg` line format moves into a fenced `~~~promote` block; every existing refusal still applies |
| S7 | Approval = a signed commit that changes the `to:` line | one tier per commit, and the signature is the only tamper evidence a free plan offers |
| S8 | Sections have owners | the engine writes Resolution, Deploy history and Current status; it refuses to run on a commit touching a section it does not own, and skips its own commits by message. The file is edited by two parties and ownership is what keeps that honest |
| S9 | The freeze point is the approval commit, not a byte-identical file | because the engine edits the same file. `git diff <approval-commit>..HEAD -- manifests/<id>.md` must show engine sections only |

## Rejected, and what killed it

| option | killed by |
|---|---|
| branch per tier in the promote repo | the ladder became a cross-branch graft on every promotion, and only the tier path is tier-scoped, so `apps.txt`, policy and the workflows would duplicate once per branch and inherit the stale-workflow hazard of §9 |
| tier directories on one branch | the duplication argument does not apply, but it still needs a fan-out guard that a single `to:` line gives for free |
| a separate generated record file | two files per promotion, against the one-document requirement |
| a hand-maintained `status:` field | exactly the retired memory-bank failure; status must be written by whatever can compute it |
| copying the engine into AnalAcres | two copies drift, and the tool is already repo-agnostic |

## Open — resume here

**The field list is not settled.** The first draft was wrong and the user asked to supply their
own. Two candidate sets were shown in conversation (21 change-metadata fields, 10 status
fields); they are not reproduced here — regenerate them from the estate rather than trusting
memory.

Gaps the estate itself suggests:

- `secrets` — the env/secret prerequisite, §14.2, the only remaining blocker to a real `uat1` rehearsal
- `migration` — AnalAcres carries `alembic/`; code without its migration is half a change
- `depends_on` — multi-step landings where order mattered (nextcloud, Jotta)
- `reversible` distinct from `back_out` prose — replaying the previous manifest is the only rollback the model promises (§11)
- `scrutiny` — whether this exact set ever ran on a lower tier; the engine knows from deploy history, and it is the failure a solo operator actually commits

Then, in order:

1. split the agreed fields by owner so nothing computable is typed by hand
2. write the template as a real file in the promote repo layout
3. the engine guards (own-commit skip, section ownership, diff-since-approval)
4. promote repo layout and runner tokens — read per app repo, write per app tier branch
5. amend the design doc: §4.5 ownership table, §4.2 second-file record, §11 rollback to a deploy-history row, plus the new decision rows
6. only then implementation

## Working-tree state

| file | change |
|---|---|
| `docs/design/promotion-model.md` | §4.5 Cross-repo promotion and §4.6 access model added; D21/D22 added; D20 narrowed; P18/P19 added; §14 item 6 added; §4.1 layout, §4.2 record example and §11 rollback de-drifted; status paragraph added |
| `promote/README.md` | Cross-repo sources section added |
| this file | new |

`promote/apps.txt` is still absent from disk although the design now requires it. The engine
still takes one `--repo-root`, and `apply` does not exist.

## Terminology, since it caused friction

| term | plain meaning |
|---|---|
| manifest | the one Markdown file written for one promotion |
| engine | the script that reads it, pins exact commits, writes the files |
| promote repo | its own repo, separate from TermiteTowers, own runner, own folders |
| tier | `dev1`, `uat1` or `prd` — a branch of the app repo |
| approval | a signed commit that changes the manifest's `to:` line |
| record | in the earlier design a second file; in the current shape, a section of the same file |
