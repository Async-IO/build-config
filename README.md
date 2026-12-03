# Async-IO build-config

Shared git hooks, build configuration, lint rules, architectural validation and Claude Code
skills for the Async-IO repositories (mirroir-mcp, mirroir-relay). Consumed as a git
submodule at `.asyncio/`.

## Quick Start

```bash
# Add to your repo
git submodule add https://github.com/Async-IO/build-config .asyncio
bash .asyncio/ci/bootstrap-repo.sh   # hooks, submodule auto-sync, shared skills

# Symlink configs
ln -sf .asyncio/cargo/clippy.toml clippy.toml
ln -sf .asyncio/cargo/rustfmt.toml rustfmt.toml
cp .asyncio/cargo/rust-toolchain.toml rust-toolchain.toml   # a copy, never a symlink (see Rust toolchain pin)

# Run validation
.asyncio/validation/validate.sh

# Import the shared AI-agent discipline rules: add this line to your CLAUDE.md
#   @.asyncio/docs/AGENTS_DISCIPLINE.md
```

## Structure

- `cargo/` — Canonical Cargo lint config, clippy.toml, rustfmt.toml, deny.toml, and `rust-toolchain.toml`, the one Rust pin every Async-IO Rust repository builds with
  (`deny.toml` is written for cargo-deny 0.19; `cargo/test-deny.sh` loads it with that version on every push)
- `validation/` — Architectural validation script (`validate.sh`, which holds the rules themselves), `test-module-lines.sh`
  (the unit-test filter its scans share, see Extending), and
  `satellite-pre-push-validate.sh`, the pre-push gate every Rust repository runs (see below)
- `hooks/` — Git hooks (pre-commit, commit-msg, pre-push); `ai-attribution.sh` holds the rules the last two share
  (see "Git hooks")
- `ci/` — Reusable CI helpers, plus `bootstrap-repo.sh` and `savoir.sh` (see below), and `mount.sh`, which tells
  every script where this checkout is mounted in the consumer
- `.github/workflows/` — reusable workflows a releasing repository calls: `release-crate.yml` and
  `notify-release.yml` (see below); `test.yml` runs every test script here
- `docs/AGENTS_DISCIPLINE.md` — Shared architectural discipline rules for AI agents, imported
  (`@.asyncio/docs/AGENTS_DISCIPLINE.md`) by each repo's `CLAUDE.md`, never copied
- `skills/` — Claude Code skills shared across repos, linked into your `.claude/skills/` by
  `bootstrap-repo.sh`; `skills/lib/` is the shell library the worktree skills source (see below)
- `vendor/llm-registre/` — submodule: the public [llm-registre](https://github.com/dravr-ai/llm-registre)
  limitation-register gates, run by `validate.sh`

## Private agent knowledge (`ci/savoir.sh`)

A repo whose `.gitignore` lists `.savoir/` keeps its rules, skills and subagent definitions in
the private `Async-IO/savoir`, cloned at `.savoir/` from `git@github.com:Async-IO/savoir.git`
(`SAVOIR_URL` overrides it). Its public `AGENTS.md` ends with `@.savoir/<repo>/AGENTS.md`, and
`.claude/skills`, `.claude/agents` and `.claude/rules` are symlinks into `.savoir/<repo>/`. It
is a real clone, not a sibling: Claude Code silently drops a `CLAUDE.md` import that leads
outside the working directory.

`<repo>` is the repository's name on its `origin` remote, without owner or `.git`:
`jfarcand/mirroir-mcp` reads `.savoir/mirroir-mcp/`, `Async-IO/mirroir-relay` reads
`.savoir/mirroir-relay/`. The checkout's directory name (`iphone-mirroir-mcp`) plays no part.
There is no override: the consumer's committed import and links name the directory, and
`savoir.sh` reports `AGENT KNOWLEDGE ABSENT` when the clone has no `<repo>/AGENTS.md`. Every
`<repo>/AGENTS.md` starts with a `PRIVATE-RULES-LOADED:` line, the self-check the public floor
tells a session to look for. Knowledge more than one repo loads lives once in `shared/`, linked
from each `<repo>/`.

`savoir.sh sync` clones `.savoir/` or fast-forwards it — never over local edits — and says
`AGENT KNOWLEDGE ABSENT` when it cannot; a cloud session's attached `../savoir` is the
fallback source, read from its `main` only and kept as the remote `sibling`, while `origin`
stays Async-IO/savoir so a push from `.savoir/` never lands in the sibling; `status` names an
origin that is not Async-IO/savoir on GitHub. `bootstrap-repo.sh` runs it at session start and `create-worktree.sh` runs it
for a new worktree, which matters because imports are read before any SessionStart hook: a
clone made by the first session's hook only serves the second. A repo that has not opted in
gets no output and no clone.

## Keeping `.asyncio` in sync (`ci/bootstrap-repo.sh`)

Git does **not** update a submodule when you pull the superproject unless
`submodule.recurse` is set. A pull that advances the `.asyncio` gitlink therefore leaves
`.asyncio/` at the old revision, and everything resolving *through* it degrades silently:
`core.hooksPath` finds no hooks (so commits and pushes run unvalidated and look clean),
`validate.sh` loses the register gates, and any `.claude/skills` symlink into
`.asyncio/skills` dangles — a dangling skill symlink raises no error, the skill simply
stops existing.

`bootstrap-repo.sh` is the cure and the vaccine. It sets the git config that makes
future pulls self-heal, then repairs the current checkout:

| Setting | Effect |
|---|---|
| `submodule.recurse=true` | pull/checkout/switch/merge/rebase/reset update `.asyncio` |
| `fetch.recurseSubmodules=on-demand` | a moved gitlink fetches the commit it now points at |
| `push.recurseSubmodules=check` | refuses to push a gitlink whose `.asyncio` commit is not on the remote |
| `core.hooksPath=.asyncio/hooks` | hooks resolve, in worktrees too |

It then checks out a missing or stale submodule (nested `vendor/` included), symlinks
every `skills/` directory holding a `SKILL.md` that this repo does not already define, and
reports dead symlinks, missing hooks and what a previous mount left behind. It **never** moves a `.asyncio` that is dirty or on a branch — it warns
instead — and it always exits 0, because a session-start hook that fails tells you
nothing useful.

Wire it into `.claude/settings.json` as a `SessionStart` hook. Every guard in that
one-liner is load-bearing, because a script that lives inside the submodule cannot
be the thing that checks the submodule out:

- `[ -f .asyncio/ci/bootstrap-repo.sh ]` — a `.asyncio` pinned *before* this script
  existed cannot run it, so the fallback must check out the pinned revision first.
- `[ -e .asyncio/.git ]` — **required before the `symbolic-ref` test.** On an
  uninitialized submodule `.asyncio/` is an empty directory, so `git -C .asyncio`
  silently walks up and answers about the *parent* repo, which always has a branch.
  Without this test the branch guard misfires exactly when `.asyncio` is missing
  entirely — a fresh clone or a new worktree, the cases that most need repairing.
- `symbolic-ref` — skips the checkout when `.asyncio` really is on a branch, so
  in-progress work there is never detached.
- `| tail -2` and the `else` branch — when the checkout fails, git's reason and a
  warning are printed. A session with no `.asyncio` runs no git hook at all, and the
  script that would say so is inside the directory that is missing.
- the final `true` — the hook always exits 0.

The one-liner is the one place that has to spell the mount directory: it runs before any
script of this repository can be asked where it is. `ci/test-bootstrap-repo.sh` reads the
command from this block and runs it, so what is published here is what is tested.

```json
{
  "hooks": {
    "SessionStart": [
      { "matcher": "", "hooks": [ { "type": "command",
        "command": "[ -f .asyncio/ci/bootstrap-repo.sh ] || { [ -e .asyncio/.git ] && git -C .asyncio symbolic-ref -q HEAD >/dev/null 2>&1; } || git submodule update --init --recursive -q 2>&1 | tail -2; if [ -f .asyncio/ci/bootstrap-repo.sh ]; then bash .asyncio/ci/bootstrap-repo.sh; else echo '⚠️  .asyncio (Async-IO/build-config) is NOT checked out: NO git hook runs in this checkout, and the shared skills and validation are missing. Run: git submodule update --init --recursive .asyncio'; fi; true"
      } ] }
    ]
  }
}
```

### What it warns about

Every problem is printed under `⚠️  bootstrap needs attention:`, and the exit status stays 0:

| Warning | Meaning |
|---|---|
| `NO GIT HOOK RUNS: core.hooksPath=… names a directory that does not exist` | git runs no hook and reports nothing; typical of a checkout whose `core.hooksPath` still names a directory an earlier layout had |
| `git hooks MISSING from core.hooksPath=…` | the directory exists but lacks `pre-commit`, `commit-msg` or `pre-push` |
| `SUBMODULE NOT CHECKED OUT` | `git submodule update` failed; git's last line follows |
| `PREVIOUS MOUNT` | a build-config checkout is still at `.build`, see below |
| `LEFTOVER: .registre/` | a `.registre` directory that is no longer a submodule of the repo |
| `DEAD symlink` | a `.claude/skills` or `.claude/agents` link whose target is gone |

### The mount directory, and moving it from `.build`

The mount is `.asyncio` by default, and no script here names it: each finds this checkout
from its own location (`ci/mount.sh`) and the consumer from git, so a repository that mounts
it elsewhere changes only its own files (`.gitmodules`, the `SessionStart` one-liner, its
links and imports).

The mount used to be `.build`, which is also where SwiftPM writes its build output: `swift
package clean` deleted the checkout, and a checkout that already held build output could not
clone the submodule. `.build` below names that previous mount, never a build directory. To
move a repository, in a worktree of it:

```bash
URL=$(git config -f .gitmodules submodule..build.url)
git submodule deinit -f .build        # removes submodule..build.* from .git/config
git rm -q .build                      # drops the gitlink and its .gitmodules section
rm -rf .build "$(git rev-parse --git-dir)/modules/.build"
git submodule add "$URL" .asyncio     # writes submodule..asyncio.url and .active
git -C .asyncio checkout -q <build-config commit>   # one that has ci/mount.sh
git add .asyncio
```

Then arm the hooks from the new mount. This is a separate step because of what it writes
(see below):

```bash
bash .asyncio/ci/bootstrap-repo.sh    # core.hooksPath=.asyncio/hooks, shared skill links
```

Then replace `.build` with `.asyncio` in the files that spell the mount: the `SessionStart`
command, `@.build/docs/AGENTS_DISCIPLINE.md` imports, `clippy.toml`/`rustfmt.toml` links,
`.claude/skills` links, workflow steps, `scripts/ci/pre-push-validate.sh`,
`scripts/ci/pre-push-validated-paths`, and any `.dockerignore` entry. A private
`.savoir/<repo>/skills` link into the mount changes from `../../../.build/skills/<skill>` to
`../../../.asyncio/skills/<skill>`. `.gitignore` is the exception: a repository whose build
tool writes to `.build` (SwiftPM) keeps, or puts back, its `.build/` line, and no
repository ignores `.asyncio`.

`.git/config` is shared by every worktree of a repository, so each write reaches them all:

| Step | What it writes to `.git/config` |
|---|---|
| `git submodule deinit -f .build` | removes `submodule..build.url` and `submodule..build.active` |
| `git submodule add … .asyncio` | adds `submodule..asyncio.url` and `submodule..asyncio.active` |
| `bootstrap-repo.sh` | sets `core.hooksPath=.asyncio/hooks`; sets `submodule.recurse`, `fetch.recurseSubmodules` and `push.recurseSubmodules` when they are not already as the table above gives them |

`core.hooksPath` is the one that matters to the other worktrees: from that moment a checkout
whose commit has no `.asyncio` (the main checkout, until the move is merged) runs no hook,
and one still on `.build/hooks` did until then. Run the bootstrap step when the other
checkouts can follow, and expect their next session to print `NO GIT HOOK RUNS` until they do.

`git mv .build .asyncio` also moves the checkout, and writes nothing to `.git/config`, but
the submodule keeps the name `.build` in `.gitmodules`, in `submodule..build.*` and in
`modules/.build`; the steps above leave no trace of the old name.

Another checkout that takes the commit keeps its old `.build` directory, untracked: the next
session's bootstrap reports it as `PREVIOUS MOUNT`, and
`rm -rf .build "$(git rev-parse --git-dir)/modules/.build"` removes it (in a SwiftPM
repository that also removes the build output, which the next build recreates).

### The rewind guard

`bootstrap-repo.sh` keeps a *pull* from leaving `.asyncio` behind. It cannot help with the
other direction: a **squash merge from a branch forked before a `.asyncio` bump** carries
that branch's older gitlink and records it over the newer one. Nothing fails — `.asyncio/`
just becomes the old revision, and everything resolving through it degrades in the silence
described above: a skill resolved through `.asyncio` disappears from every session, and the
only symptom is a `DEAD symlink` line in the session-start banner.

So `hooks/pre-commit` refuses a commit that moves a submodule pointer to an **ancestor** of
the current one:

```
❌ .asyncio would move BACKWARDS 1 commit(s):
     dbbb7eae  →  19315089
   Keep the newer pointer:
     git restore --staged .asyncio && git submodule update --init --recursive .asyncio
```

A deliberate rollback stays possible — stage the submodule by itself and the guard warns
instead of refusing. When the submodule is not checked out the direction cannot be
determined, and the hook says so rather than passing quietly. `hooks/test-pre-commit.sh`
makes every one of those paths fire.

## Git hooks

`bootstrap-repo.sh` points `core.hooksPath` at `.asyncio/hooks`, so every repository runs the
same three hooks; a repo keeps no `.githooks/` of its own.

### pre-commit

Each check is keyed on what is staged, so a repo without that file type is never touched:

| Check | Refuses |
|---|---|
| secrets | Terraform state and plan files (`*.tfstate`, `tfplan`), which embed plaintext secrets |
| rewind guard | a submodule pointer moved backwards with other work staged (below) |
| license block | a staged `.swift` or `.rs` file (`Package.swift` excepted) whose line 2 is not ` * Copyright … Async-IO.org`, i.e. without the Async-IO Apache 2.0 block |
| ABOUTME | a staged `.swift` or `.rs` file whose two lines right after the block's closing ` */` do not each carry `ABOUTME:` |
| backups | `.bak`, `.orig`, `.tmp`, `.swp`, `old_*`, `*_old.*`, `*.old.*` files |
| repo-local | whatever `scripts/ci/pre-commit-local.sh` refuses (below) |

**Repo-local extension.** A check only one repository can run — mirroir-mcp's `swift build` and
its MCP protocol-compliance probe — lives in that repository as `scripts/ci/pre-commit-local.sh`.
When the file exists, `hooks/pre-commit` runs it with `bash`, from the repository root, after
every shared check passed, with the staged index in place (`git diff --cached --name-only`
lists what the commit holds). Its exit status is the hook's: non-zero refuses the commit. A
file that exists but cannot be read refuses the commit too. No file, no extra step.

```bash
#!/bin/bash
# ABOUTME: mirroir-mcp's own pre-commit checks, run by .asyncio/hooks/pre-commit
# ABOUTME: swift build when Swift is staged, then the MCP compliance probe
set -euo pipefail
if git diff --cached --name-only --diff-filter=ACM | grep -q '\.swift$'; then
    swift build
fi
```

### commit-msg

| Rule | Value |
|---|---|
| subject | conventional: `type(scope): description`, type one of `feat fix docs style refactor test chore perf ci build revert`; a scope may join areas with `\|`; `!` before the colon marks a breaking change |
| subject length | at most 100 characters |
| line 2 | blank (git joins adjacent lines into one subject) |
| length | at most 2 non-blank lines: the subject and one line of detail |
| attribution | no AI identity or attribution line (see "No AI attribution") |

Git's `#` comment lines, trailing blank lines and the diff `git commit -v` adds below the
scissors line are not counted. `hooks/test-commit-msg.sh` makes each rule fire.

### pre-push

It refuses AI-attributed commits first, then gates the push on validation, below.

## Pre-push gate

`hooks/pre-push` looks for `scripts/ci/pre-push-validate.sh`. When a repo has one, the hook runs
no gate of its own and admits a push only when `.git/validation-passed` holds
`<unix time> <sha>` naming HEAD and under 15 minutes old. When it has none, the hook falls back
to an inline gate that clippies only the changed crates and never runs a test.

Every Rust repository therefore carries that script as a thin wrapper around
`validation/satellite-pre-push-validate.sh`, so one gate serves them all:

```bash
#!/bin/bash
cd "$(dirname "${BASH_SOURCE[0]}")/../.." || exit 1
GATE=.asyncio/validation/satellite-pre-push-validate.sh
if [ ! -f "$GATE" ]; then
    echo "BLOCKED: $GATE is missing. Run: git submodule update --init --recursive .asyncio"
    exit 1
fi
SATELLITE_CARGO_DIR=runner SATELLITE_FEATURES="--all-features" exec bash "$GATE" "$@"
```

**A Cargo workspace below the root.** `SATELLITE_CARGO_DIR` names it, relative to the
repository root (mirroir-mcp: `runner`; default: the root). The gate refuses a directory with no
`Cargo.toml`, and an absolute path. fmt, clippy, the tests and the cargo version check run
there, so the `rust-toolchain.toml` beside that `Cargo.toml` selects the cargo. `validate.sh`
reads the same variable: its Rust scans (`src/`, `crates/`, `tests/`) and the
`rust-toolchain.toml` copy are read in the workspace, while `.github/`, Dockerfiles,
`registre.toml`, `validation-patterns.local.toml` and the ignored-tests allowlist stay at the
root. The marker is still written to the repository's git dir.

**Scoping the marker.** A repository where the gate covers only part of the tree (Swift built
and tested by its own CI beside a Rust workspace in `runner/`) lists the paths the gate
validates in `scripts/ci/pre-push-validated-paths`, one extended regex per line, read like
`pre-push-gated-paths` below:

```
# The Cargo workspace and the shared config its gate reads.
^runner/
^\.asyncio$
```

A push that changes none of them needs no marker, and the hook says so; any match, a rename or
deletion out of those paths, an unreadable file, an invalid pattern or a file with no pattern
puts the push back at the marker gate. Without the file every non-inert push needs the marker.

A push that changes only prose and agent config (`.md`, `.claude/`, `.asyncio`, `.gitignore`,
`LICENSE*`) skips that gate. A repo whose validation reads some of those paths, such as prompts
kept as Markdown, lists them in `scripts/ci/pre-push-gated-paths`: one extended regex per line,
`#` starting a comment line. The file can only narrow the skip, and an unreadable file or an
invalid pattern gates every push. A repo on the inline gate has no use for it: that gate reads no
Markdown.

The `.asyncio` gitlink pins a commit, so a repository gets the gate, and any later change to it,
only when its `.asyncio` pointer moves to a commit that has it.

| Tier | Runs |
|---|---|
| toolchain | refuses a cargo older than 1.97, which would ignore `build.warnings` |
| 0 | `validation/validate.sh` (the hook's inline tier, which the marker path skips) |
| 1 | `cargo fmt --all -- --check` |
| 2 | `CARGO_BUILD_WARNINGS=deny cargo clippy --workspace --all-targets $SATELLITE_FEATURES` |
| 3 | `cargo test --workspace $SATELLITE_FEATURES` with warnings denied; a run where no test ran fails |

`SATELLITE_FEATURES` defaults to `--all-features`; set it to what the repo's CI passes. Any earlier
marker is deleted first, so only a run that passed every tier leaves one.
`validation/test-satellite-pre-push-validate.sh` makes every tier fire on a throwaway crate, at
the root and in a `runner/` subdirectory, and proves the hook admits the marker;
`hooks/test-pre-push.sh` covers the gated and validated paths.

## Rust toolchain pin

Every Async-IO Rust repository builds with one Rust: the `channel` in
`cargo/rust-toolchain.toml`, today `1.100.0`. Every Rust repo keeps its own copies of it, and `validation/validate.sh` fails a repo where any copy differs:

| Copy | Must be |
|---|---|
| `rust-toolchain.toml` beside the workspace's `Cargo.toml` (required; `$SATELLITE_CARGO_DIR/rust-toolchain.toml` for a workspace below the root) | `channel` = the pin |
| `dtolnay/rust-toolchain@<ref>` anywhere under `.github/` (workflows and composite actions) | `@<pin>`; `@stable`, `@master`, `@nightly` float |
| a `toolchain:` input, `rustup default/install <x>`, `cargo +<x>` under `.github/` | the pin |
| `FROM rust:<tag>` in any Dockerfile | `<major.minor>-…` or `<pin>-…` of the pin; `rust:1`, `latest`, `slim` float |
| `rust-version` in a `Cargo.toml` | the pin's `major.minor` (or the full pin); required in every `[package]` not marked `publish = false` |

The repo file is a copy, not a symlink: rustup reads it before `.asyncio` is checked out, and a
symlink into a missing submodule dangles without an error. Because the check lives in
`validate.sh`, it runs in the pre-push hook (a Dockerfile, `.github/actions/` or bare `.asyncio`
change triggers it) and in every consumer's CI.

**Bumping the pin:**
1. Here: change `channel` in `cargo/rust-toolchain.toml` and the `dtolnay/rust-toolchain@` refs
   in `.github/workflows/` (`test-validate.sh` fails until they match). Land it.
2. In each repo, one commit: move `.asyncio`, then update every copy the check names. Run
   `.asyncio/validation/validate.sh` to list them; it passes when none is left. Fix the new
   clippy lints the release brings in the same commit.

The repo that is not bumped stays green on its old `.asyncio` until its next `.asyncio` move, which
names every stale copy.

## No AI attribution

A commit credits only the human who makes it. `hooks/commit-msg` refuses a commit whose author
or committer (`git var GIT_AUTHOR_IDENT` / `GIT_COMMITTER_IDENT`) is named exactly `Claude` or
has an `@anthropic.com` address, and a message line matching `hooks/ai-attribution.sh`: a
Co-Authored-By for Claude or Anthropic, `Generated with`, 🤖, a `Claude-Session:` trailer, a
`claude.ai/code` link, or `noreply@anthropic.com`. It runs for `git commit` (with `--amend` and
after `merge --squash`) and for `git merge` itself, which never runs pre-commit. Cherry-pick,
revert, rebase and `commit --no-verify` run no commit hook, so `hooks/pre-push` judges again every
pushed commit that no remote has yet, lists each offending sha with the reason, and prints the
amend or rebase that fixes it; history already on a remote never blocks a push.
`hooks/test-attribution.sh` makes each path fire.

## Reusable release workflows

A Rust repository can cut its releases through `release-crate.yml` and announce them through
`notify-release.yml`, both called at `@main`: a fix here reaches every repo's next release with
no pin to move. A public repo's workflows are
callable from the org's private repos. `test.yml` runs actionlint over both on every push.

`release-crate.yml` bumps the root crate and its lockstep members (their `[package]` version
and every `path` + `version` requirement one places on another), verifies the result, updates
only the workspace entries of `Cargo.lock`, prepends a `CHANGELOG.md` entry when the repo keeps
one, points the README's dependency snippets at the new version, commits, and pushes `main` and
the tag in **one `git push --atomic`**, so an orphaned tag cannot happen. It then publishes to
crates.io and creates the GitHub release.

| Input | Meaning |
|---|---|
| `bump` | `patch`, `minor` or `major` |
| `members` | member directories released in lockstep with the root crate |
| `publish` | crates to publish to crates.io, in dependency order; empty publishes nothing |
| `check` | a command the bumped tree must pass before it is committed |
| `ci_workflow` | refuse to release while main's latest run of this CI is not green (grant `actions: read`) |
| `private_git_deps` | resolve private Async-IO git dependencies with the `RELEASE_PAT` secret |
| `tag` | republish an existing tag to crates.io: no bump, no commit, no GitHub release |

Secrets: `CARGO_REGISTRY_TOKEN` (with `publish`), `RELEASE_PAT` (with `private_git_deps`).
Outputs: `version` (no `v` prefix) and `prev_tag`. The caller grants `contents: write`, and keeps
its repo-specific jobs (binaries, images, Homebrew) behind `needs:` on the calling job.

```yaml
jobs:
  release:
    uses: Async-IO/build-config/.github/workflows/release-crate.yml@main
    with:
      bump: ${{ inputs.bump }}
      members: crates/mirroir-relay-core crates/mirroir-relay-server
```

`notify-release.yml` sends one `repository_dispatch` with `{ version, sha }`: the version without
its `v` prefix and the commit its tag names. Inputs: `event` (the receiving lane's event type),
`version` (empty announces the latest release) and `repository` (required: the `owner/repo`
that receives it); secret `DISPATCH_TOKEN`.

## Shared skills

`skills/` ships Claude Code skills every consumer exposes through a symlink in its
`.claude/skills/` (`bootstrap-repo.sh` creates the links; commit them). Each is a `SKILL.md`,
optionally with the script it wraps. A directory without a `SKILL.md` is not a skill and is
never linked: `skills/lib/worktree.sh` is the library the worktree scripts source, found
through each script's own path with every symlink resolved, so it works whether the script
runs as `.claude/skills/<skill>/…` or `.asyncio/skills/<skill>/…`.

A skill only belongs here when more than one repo uses it. A submodule needs a second update
step to move, so a consumer can sit on the newest commit and still resolve the skill through a
stale `.asyncio` — the symlink dangles and the skill silently stops existing. A skill one
repository uses lives with that repository's agent knowledge in the private Async-IO/savoir
(`.savoir/<repo>/skills/`, reached as `.claude/skills/<name>/`), and `savoir.sh` takes the
second step at every session start and loudly when it cannot.

| Skill | Purpose |
|---|---|
| `register-limitation` | file a limitation issue (through the repo's `carnet create`), write the `LIMITATION(registre#n)` marker, ledger a dark launch |
| `create-worktree` | a feature branch in its own worktree, with `.asyncio` checked out (else no hook runs there), `.envrc`/`.mcp.json` copied when present, and the session's ownership stamp |
| `finish-worktree` | rebase onto `origin/main`, the repo's pre-push gate, push, CI; then `merge-and-cleanup.sh` squash-lands on `main` and removes the branch and worktree; `prune-stale-branches.sh` deletes leftover branches whose work is provably on `main` |

### Worktree skills

Every Async-IO repository lands work the same way — no pull request, a squash onto `main` — so the
scripts live here once instead of drifting per repo. Nothing in them names a repository:

- **Repo identity** — `owner/name` comes from `origin`'s configured URL (`gh repo view` when
  that is not a GitHub URL) and names the `gh run list --repo` command and the Actions link
  they print. A remote that is neither prints no link rather than a guessed one.
- **The gate** — `scripts/ci/pre-push-validate.sh` when the repo has one (its own, or the
  wrapper above). Without one, the scripts say so and the push runs
  `hooks/pre-push`'s inline gate; they refuse to push at all when that hook is not armed
  either (`git rev-parse --git-path hooks` has no executable `pre-push`).
- **Worktree layout** — `<parent of the main worktree>/<prefix>-<branch, / as ->`, where
  `<prefix>` is the main worktree's directory name. A repo whose worktrees carry another name
  commits a `.claude/worktree.conf`, read from the main worktree and never sourced:

  ```
  # Feature worktrees are <parent of the main worktree>/<prefix>-<branch>.
  prefix = mirroir-mcp
  ```

  A checkout cloned under another directory name (`iphone-mirroir-mcp`) sets it when its
  worktrees should carry the repository's name. A prefix must be one plain directory name, or
  the scripts refuse it.
- **Hand-off** — `finish-worktree.sh` writes `<branch>|<worktree>` to
  `.claude/skills/.last-feature-branch` in the main worktree, where `merge-and-cleanup.sh`
  runs and reads it.

`merge-and-cleanup.sh` refuses when it is off `main` or outside the main worktree, when
uncommitted work in the main worktree overlaps the branch, when anything is staged there
(the squash commit takes the whole index), when local `main` cannot fast-forward to
`origin/main` or carries commits it lacks, and when `origin/main` moves during the gate or
the push is rejected — the squash then stays on local `main`, the recovery is printed, and
nothing is cleaned up. Cleanup runs only once the work is on `origin/main`, and the remote
branch is deleted last; a rerun after a squash landed by hand finds nothing to merge and
only cleans up. A squash that moves `.asyncio` is validated on the new `.asyncio`
(`git submodule update` before the gate), and a worktree carrying the submodule is
`deinit`ed before `git worktree remove --force`. Because that removal destroys whatever the
tree holds, it only removes the tree git has the branch checked out in (`feature/a-b` and
`feature-a/b` share a directory name) and only when the tree holds nothing a commit lacks,
its git-ignored `.savoir/` clone included (edits, or commits no remote has) — checked before
the squash, and again before the removal, where it stops with exit 3.

`skills/test-worktree-skills.sh` builds a throwaway `.asyncio` from this checkout, a consumer
with a bare origin and a stub gate, and drives every path above through real hooks. It also
pins `skills/lib/worktree.sh`'s facts from both kinds of worktree — main versus current root,
the feature path, the hand-off file — and the ownership stamp the status line reads.

Adopting them in a repo that carries its own copies:

1. Move `.asyncio` to a commit that has them (`git -C .asyncio checkout <sha>`, `git add .asyncio`).
2. `git rm -r .claude/skills/finish-worktree .claude/skills/create-worktree` (and
   `.claude/skills/lib` where it exists): a real directory shadows the shared skill forever.
   Anything else that sourced the old `lib/worktree.sh` sources the **main** worktree's
   `.asyncio/skills/lib/worktree.sh` instead — a worktree added by hand has an empty `.asyncio`
   until its submodule is initialized — and a local test of that library goes, since
   `skills/test-worktree-skills.sh` covers it here.
3. `bash .asyncio/ci/bootstrap-repo.sh`, then `git add .claude/skills/finish-worktree
   .claude/skills/create-worktree` to commit the two links.
4. When existing worktrees use another prefix, commit `.claude/worktree.conf` as above.

## Limitation register

`validate.sh` runs the llm-registre gates: deferral prose ("is the follow-up", "not yet wired")
is banned unless the line carries a `LIMITATION(registre#n):` marker naming the limited item and
pointing at a filed issue, and dark-launched features need a `feature-phases.yaml` entry with a
review date. Point it at your tracker with a `registre.toml` at your repo root:

```toml
tracker        = "jfarcand/mirroir-carnet"
require_ledger = true
```

Those gates check a marker's shape. `limitation-gates.sh --verify-tracker` also checks that every
marker names an issue that exists on the tracker, is open, and carries the `limitation` label. It
reads the tracker over GitHub REST, so `validate.sh` never runs it at pre-push; a repo holding a
tracker read token runs it from a scheduled workflow instead.

Because it is a nested submodule, clone and CI checkout must be **recursive**
(`git submodule update --init --recursive`, `submodules: recursive` in actions/checkout).

## Tests

Every test script here runs on each push through `.github/workflows/test.yml`, which also
fails when a tracked `test-*.sh` or `*.test.sh` is not one of its steps:

| Script | Covers |
|---|---|
| `hooks/test-pre-commit.sh` | the rewind guard, license and ABOUTME headers, backup files, the repo-local extension |
| `hooks/test-commit-msg.sh` | conventional subject, subject length, blank line 2, the 2-line cap |
| `hooks/test-attribution.sh` | AI identity and attribution in commit-msg and pre-push |
| `hooks/test-pre-push.sh` | the shared-validation tier, gated paths, validated paths |
| `validation/test-satellite-pre-push-validate.sh` | every gate tier, at the root and with `SATELLITE_CARGO_DIR` (needs the pinned toolchain) |
| `validation/test-validate.sh`, `validation/test-test-module-lines.sh` | validate.sh's rules, the pin check, `SATELLITE_CARGO_DIR`, the test-module filter (need ripgrep) |
| `ci/savoir.test.sh` | savoir.sh, its directory mapping, bootstrap and create-worktree |
| `skills/test-worktree-skills.sh` | create-worktree, finish-worktree, merge-and-cleanup, prune |

Run them with `bash <script>`; each prints its passes and failures and exits non-zero on a
failure. Point `core.hooksPath` at `hooks` in a clone of this repo so its own commits run them.

## Provenance

Derived from [dravr-build-config](https://github.com/dravr-ai/dravr-build-config) (MIT OR
Apache-2.0); see `NOTICE`.

## Extending

Create `validation-patterns.local.toml` in your repo root to add project-specific rules. Local rules extend (never weaken) the baseline.

### Unit tests in `src/`

`validate.sh`'s unwrap/expect/panic, mock and underscore-name scans skip a file's trailing
`#[cfg(test)] mod tests { ... }` through `validation/test-module-lines.sh`: a unit test's
`unwrap` is test code, exactly as it is under `tests/`. The filter assumes the Rust convention
(an inline test module, attached to a column-0 `#[cfg(test)]`, as the file's last item), and
`validate.sh` reports every file that breaks it as a warning and scans that file whole, test
module included, so a layout the filter would misread can only add matches, never hide one. A
filter or an rg that cannot run fails the validation rather than reading as a clean tree. A
repo that wants a broken layout to fail sets, in `validation-patterns.local.toml`:

```toml
[test_modules]
enforce_layout = true
```

A repo's own scans can reuse the filter: pipe `rg -n --with-filename PATTERN crates/*/src`
through `.asyncio/validation/test-module-lines.sh`. `validation/test-test-module-lines.sh` pins it.
