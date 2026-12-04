# DevOps: environments, builds, versions, and deploys

This doc explains how Test01 is configured, tested, built, and released in each environment, and how app and server versions stay compatible. Any rebuild of the system should provide the same environments, settings, and compatibility rules. The commands are specific to the current technology: Expo and EAS for the app, Node for the server.

## Environments

| | Automated tests | Development | Staging | Production |
|---|---|---|---|---|
| **Purpose** | Server API tests on every change | Day-to-day work | Try a release candidate before it goes live | Real users |
| **App** | none | Expo Go, live reload | `staging` APK | `production` APK |
| **App name / ID** | — | Test01 (Dev) / `com.test01.app.dev` | Test01 (Staging) / `com.test01.app.staging` | Test01 / `com.test01.app` |
| **Server** | started inside the test process | `npm run dev` on the dev machine, port 3000 | a separate server process on port 4000 (dev machine for now) | an always-on host, not chosen yet |
| **Database** | new in-memory SQLite for every test | SQLite, `server/data/test01.db` | **planned:** a database server, not chosen yet. For now, its own SQLite file, e.g. `server/data/staging.db` | **planned:** a database server, not chosen yet, backed up |
| **Shared state** (rate limits, caches) | process memory | process memory (one process) | process memory until Valkey is set up there; then Valkey (`VALKEY_URL`) | Valkey (`VALKEY_URL`) |
| **Transport** | in-process | HTTP on the LAN | HTTP on the LAN | **HTTPS only** (the production build refuses anything else) |

Each app variant has its own app ID, so the Dev, Staging, and production apps can be installed on the same phone side by side. Each keeps its own login. Each server has its own database, so the environments never share data.

**Containers.** Use podman and buildah, not Docker. Container files are named `Containerfile`. Kubernetes runs any OCI image, so podman-built images need no changes.

**Data store plan.** SQLite is for development and tests only. Staging and production will use a client-server relational database, so that several server instances can run against the same data. The database hasn't been chosen yet. Shared state between instances, such as rate-limit counters, goes in Valkey, the open-source fork of Redis, and never in process memory. The rate limiter ([0002](features/0002-rate-limiting.md)) already supports Valkey through `VALKEY_URL`. Without it, counters are kept in process memory, which is fine for development and tests only. Until this is built, the server supports only one instance per database. It doesn't need sticky load balancing, because sessions live in the database. The work is tracked in [backlog/README.md](backlog/README.md).

## Configuration reference

### App (applied when the app is bundled or built, in `app/app.config.ts`)

| Variable | Values | Effect |
|---|---|---|
| `APP_VARIANT` | `development` (default), `staging`, `production` | Sets the app name suffix, the app ID, the URL scheme (`test01-dev`, `test01-staging`, `test01`), and whether plain HTTP is allowed. Any other value fails the build. |
| `API_URL` | e.g. `http://10.0.0.78:4000`, `https://api.example.com` | The backend address, without the `/api/v1` part. Required for staging and production builds, which fail without it. Production builds also fail unless it starts with `https://`. In development it's optional: without it, the app uses port 3000 on the machine that serves the JavaScript bundle. |

How it works:
- `app.json` holds the shared settings.
- `app.config.ts` adds the per-variant settings on top and stores `variant` and `apiUrl` in the config's `extra` field. The app reads them at runtime through `expo-constants` (`app/src/api.ts`).
- Android blocks plain-HTTP requests in release builds unless the build allows them. `app.config.ts` allows them through the `expo-build-properties` `usesCleartextTraffic` setting, which is on for development and staging and off for production.

The app version comes from `version` in `app/app.json`. Every non-production screen shows a small footer with the variant, the app version, and the server address, e.g. `staging · v0.1.0 · http://10.0.0.78:4000`, so you can always tell which build is talking to which server. Production builds don't show it.

### Server (environment variables, optionally from `server/.env`)

| Variable | Default | Effect |
|---|---|---|
| `PORT` | `3000` | Port to listen on |
| `HOST` | `0.0.0.0` | Interface to listen on. `0.0.0.0` lets phones on the LAN connect. |
| `DB_PATH` | `server/data/test01.db` | SQLite database file. It's created, and its schema updated, on startup. |
| `MIN_APP_VERSION` | `0.0.0` | Apps reporting an older version get `426 UPGRADE_REQUIRED` (see below). |
| `VALKEY_URL` | unset | Valkey for shared state such as rate-limit counters, e.g. `redis://127.0.0.1:6379/0`. The last number picks the Valkey database, so environments sharing a Valkey server can use different ones. Unset: counters in process memory, for one process only. See [features/0002-rate-limiting.md](features/0002-rate-limiting.md#configuration). |
| `TRUST_PROXY` | unset (off) | Set only behind a reverse proxy or load balancer: a comma-separated list of the proxy IPs or CIDRs, or `true` for any proxy. The client address for rate limiting is then read from `X-Forwarded-For`. Clients that connect directly could fake that header, so leave it unset otherwise. |

`npm run dev` and `npm start` load `server/.env` if it exists (see `server/.env.example`). Variables set in the shell take precedence, so one checkout can run several servers.

## API versioning and app compatibility

Installed apps stay on whatever version they were installed at until someone updates them. So the server must keep serving older apps. These rules make that work:

1. **Versioned paths.** Every endpoint is under `/api/v<N>/`; it's currently `/api/v1`. Within a version, changes must be **backward compatible**: new endpoints, new optional request fields, and new response fields are fine. Removing or renaming fields, changing their meaning, or adding required inputs is not. A breaking change needs `/api/v2`, and the server keeps serving `/api/v1` until no supported app uses it.
2. **The app reports its version.** Every request from the app carries `X-App-Version: <app version>`, e.g. `0.1.0`.
3. **Minimum app version.** If `X-App-Version` is lower than `MIN_APP_VERSION`, any `/api/v1/*` request except `/api/v1/meta` gets:
   ```json
   426 { "error": { "code": "UPGRADE_REQUIRED", "message": "A newer version of the app is required. Please install the latest version." } }
   ```
   - Versions are compared as dotted numbers, part by part: `1.10.0` > `1.9.0`, and missing parts count as 0.
   - Requests without the header aren't checked. That covers curl, tests, and monitoring.
   - `/api/health` and `/api/v1/meta` are never blocked.
4. **What the app does on a 426.** On any `UPGRADE_REQUIRED` response, the app replaces every screen with **Update required**: the heading "Update required", the subtitle "You have version <x.y.z>.", and the text "This version of the app is no longer supported. Please install the latest version, then open the app again. You will not need to log in again." The saved session is kept, so after updating, the user is still logged in.
5. **Unknown paths.** These return `404 { "error": { "code": "NOT_FOUND", "message": "Not found." } }`.

### Shared endpoints

- `GET /api/health` → `200 {"status":"ok"}`. Has no version prefix and is never blocked; it's for uptime checks.
- `GET /api/v1/meta` → `200 {"apiVersion":1,"serverVersion":"0.1.0","minAppVersion":"0.0.0"}`. `serverVersion` is the `version` from `server/package.json`. Use it to check which server version an environment is running.

### Versions to bump

| What | Where | When |
|---|---|---|
| App version | `version` in `app/app.json` and `app/package.json` | Set by the release PR (see [Versioning and releases](#versioning-and-releases)). Don't edit it by hand. |
| Android build number (`versionCode`) | EAS servers (`appVersionSource: remote` in `app/eas.json`) | Raised by EAS on every staging or production build (`autoIncrement`) |
| Server version | `version` in `server/package.json` | Set by the release PR. Don't edit it by hand. |
| `MIN_APP_VERSION` | server environment | Only when old apps must stop working, e.g. after a security fix or the removal of an old API version |
| API version | `API_VERSION` in `server/src/app.ts`, and the `/api/v1` prefix in `app/src/api.ts` | Only for breaking API changes |

## Database changes

- The schema is changed by an ordered list of SQL migrations, `MIGRATIONS` in `server/src/db.ts`. The database records how many have run in `PRAGMA user_version`. On startup, the server runs any missing migrations, each inside a transaction.
- **Two processes starting at once** on the same database file (a dev server restarting while another is still up) can both find a migration missing. So `openDb`:
  1. sets `PRAGMA busy_timeout = 5000` when the database opens, before the other pragmas, so a process that finds the write lock taken waits up to 5 seconds instead of failing at once;
  2. starts each migration's transaction with `BEGIN IMMEDIATE`, which takes SQLite's write lock at the start, so the second process waits for the first;
  3. reads `user_version` again inside that transaction, and skips the migration if the other process already applied it;
  4. sets `PRAGMA busy_timeout = 0` after the migration loop, whether or not a migration ran. `node:sqlite` is synchronous, so a busy wait during a request would block the whole server: requests and the expired-session sweep fail at once on a busy database instead.
  
  This needs the file in WAL mode, which every database `openDb` creates is. Known gap: two processes creating a brand-new file at the same moment can still fail, at the WAL pragma. It covers SQLite only; running migrations once per deploy belongs to the staging and production database item in the backlog.
- Never edit a migration that has shipped. Add a new one instead.
- Keep schema and queries portable (plain types, no SQLite-only features), because staging and production will move to a different database. See the data store plan under [Environments](#environments).
- Make migrations compatible with the app versions still in use: add columns and tables rather than renaming or dropping them while older code still depends on them.
- Before a production deploy, test the new server against a **copy of the production database** in staging: copy the file and point staging's `DB_PATH` at the copy.

## Versioning and releases

The **server** and the **app** each have their own version, in [SemVer](https://semver.org) form `MAJOR.MINOR.PATCH`, and their own changelog: `server/CHANGELOG.md` and `app/CHANGELOG.md`. Nobody edits versions or changelogs by hand. They come from the commit messages on `main`.

### What counts as a patch, minor, or major change

| Bump | Server | App |
|---|---|---|
| **Major** | A breaking API change: a new `/api/vN`, or stopping support for an API version or for old apps | A deliberate big break, e.g. a redesign that drops a feature. Rare. |
| **Minor** | New endpoints, new optional fields, new behavior old apps don't notice | New screens or features |
| **Patch** | Bug fixes, security fixes that change no behavior a client relies on, performance | Bug fixes and small visual fixes |
| **None** | Docs, tests, CI, refactoring, tooling | Same |

**Before 1.0.0** (both components are 0.x now), a breaking change bumps the *minor* number, e.g. 0.3.0 → 0.4.0, and features also bump the minor number. Declare 1.0.0 by hand (see "Overriding the version" below) once the API is meant to be stable. Raising `MIN_APP_VERSION` isn't a version bump: it's an operational decision. Write it up in the release notes of the server release that needs it.

### Commit messages: Conventional Commits

Every commit on `main` follows [Conventional Commits](https://www.conventionalcommits.org): `type(scope): summary`.

| Type | Meaning | Version bump |
|---|---|---|
| `feat` | A new feature | minor |
| `fix` | A bug fix | patch |
| `perf` | A performance improvement | patch |
| `revert` | Reverts an earlier commit | patch |
| `feat!`, `fix!`, … (`!` before the colon) | A breaking change | major (minor before 1.0) |
| `docs`, `test`, `refactor`, `build`, `ci`, `chore`, `style` | No change to shipped behavior | none |

- **Dependency updates:** `fix(deps): update fastify to 5.13` when it changes what ships, which gives a patch release. Use `chore(deps): …` for dev-only tooling, which gives no release. This is the convention Dependabot and Renovate use.
- **Scope** (optional): `app`, `server`, `docs`, `ci`, `repo`, `deps`, or `release`. It's for readers. The component a change belongs to comes from the **paths it touches**: `server/…` goes into the server's next release, and `app/…` into the app's. A commit touching both goes into both.
- **The summary becomes a changelog line,** so write it for someone reading release notes: "rate limiting of login and signup", not "address review".
- Examples: `feat(server): rate limiting of login and signup`, `fix(app): keep the form contents after a 429`, `feat(server)!: remove /api/v1`.
- **Breaking changes must have the `!` in the PR title.** Only the title reaches `main` (see below), so a `BREAKING CHANGE:` footer in a commit inside the PR is lost. Explain what users must do in the PR description, and in the release PR's notes when it comes up.

How it's enforced:
- **Locally:** the `commit-msg` hook (`.husky/commit-msg`) runs commitlint (`commitlint.config.mjs`) and rejects anything else.
- **PRs are squash-merged,** so each PR becomes one commit on `main` and **the PR title is its message**. Commits inside a PR branch only need to pass the hook. The title is what ends up in the changelog, and CI checks it (`pr-title` job).
- **Repo settings (once):** Settings → General → Pull Requests: allow **squash merging** only, and set its default commit message to **"Pull request title"**. The squash commit then has no body, so commit footers such as `BREAKING CHANGE:` or `Release-As:` never reach `main`. That's why breaking changes use `!` in the title, and a forced version uses the config (below).
- The `pr-title` job checks the title with the **base branch's** commitlint rules and version: it checks out the PR's base commit, not the PR. So a PR can't loosen `commitlint.config.mjs` or `package-lock.json` to pass its own check. A PR that changes the rules, e.g. adding a scope, is checked against the old rules and can't use the new scope in its own title yet.
- Reviews of changes to `.github/` still matter. GitHub runs a PR's *own* version of the workflow files, so a PR that edits `pr-title.yml` could skip the check. Only `pull_request_target` (forbidden by `AGENTS.md` rule 5) or an organization ruleset with required workflows could prevent that, and neither fits here. The person merging can also type any commit message, so the check is there to catch mistakes, and review catches the rest.

### Releasing: release-please

[release-please](https://github.com/googleapis/release-please) runs on every push to `main` (`.github/workflows/release-please.yml`). It works out the next version for each component from the commits since that component's last release, then opens or updates a single **release PR** titled `chore(release): release main`. That PR:
- bumps `server/package.json` (and its lockfile), and `app/package.json`, its lockfile, and `app/app.json` (`expo.version`)
- adds the new entries to each `CHANGELOG.md`
- updates `.release-please-manifest.json`, which records each component's current version

Nothing is released until you **merge the release PR**. Merging it creates the git tags (`server-v0.2.0`, `app-v0.2.0`) and a GitHub release for each component. Then deploy or build from those tags. See [Production: release](#production-release). Until then, the release PR keeps updating as more changes merge, so releasing is a decision rather than a side effect of merging.

Files: `release-please-config.json` (components, changelog sections, PR title, and `bootstrap-sha`, the commit before which history is ignored) and `.release-please-manifest.json` (current versions).

**Overriding the version** (e.g. declaring 1.0.0): in a normal PR, add `"release-as": "1.0.0"` to that component's entry under `packages` in `release-please-config.json`. Once the release is out, remove it in the next PR, or every later release would also try to be 1.0.0. A `Release-As:` commit footer also works in release-please, but it doesn't survive squash merges here.

**Authentication: a GitHub App, not `GITHUB_TOKEN`.** The repo setting "Allow GitHub Actions to create and approve pull requests" stays **off**. That setting lets any workflow approve its own PRs, which can get around required reviews. Instead, release-please uses a token from a small GitHub App that is installed only on this repo. The token is created fresh on each run, expires within an hour, and is narrowed in the workflow to contents, pull-requests, and issues write. A side benefit: PRs opened with `GITHUB_TOKEN` don't trigger other workflows, so CI wouldn't run on the release PR. With an App token it does. Setup, once:
1. GitHub → Settings → Developer settings → **GitHub Apps → New GitHub App**.
   - Name: e.g. `test01-release-please`. Homepage URL: the repo URL.
   - **Webhook:** untick "Active".
   - **Repository permissions:** Contents: Read and write. Pull requests: Read and write. Issues: Read and write, which release-please uses for its labels. Leave everything else at No access.
   - **Where can this GitHub App be installed?** Only on this account.
2. Create the App. On its page, note the **Client ID**. Under "Private keys", **generate a private key**, which downloads a `.pem` file.
3. **Install App** → only select repositories → `Test01`.
4. In the Test01 repo → Settings → **Environments → New environment**, named `release`:
   - **Deployment branches and tags:** "Selected branches and tags" → add the branch rule `main`.
   - **Environment secrets:** `RELEASE_APP_PRIVATE_KEY` = the whole contents of the `.pem` file. Then delete the downloaded file.
5. In the Test01 repo → Settings → Secrets and variables → Actions → **Variables** tab → New **repository** variable: `RELEASE_APP_CLIENT_ID` = the Client ID.

Why the split: the private key is the sensitive part. As an environment secret limited to `main`, only jobs that run on `main` and name `environment: release` can read it. A workflow someone pushes on another branch can't, which a repository secret wouldn't prevent. The Client ID isn't secret, and it must be a repository variable because the job's `if:` that checks it is evaluated before the job enters the environment.

Until `RELEASE_APP_CLIENT_ID` is set, the release workflow's job is skipped rather than failing. Each run shows up as a deployment to `release` on the repo page. That's expected: GitHub records every job that uses an environment as a deployment.

## CI

`.github/workflows/ci.yml` runs on every PR and every push to `main`:

| Job | What it does |
|---|---|
| `server` | `npm ci` and `npm run check` (typecheck and tests) in `server/`, with a Valkey 9 service container and `VALKEY_URL` set, so the Valkey store tests run too |
| `app` | `npm ci` and `npm run check` (typegen, lint, typecheck) in `app/` |
| `scripts` | `npm ci` at the root; ShellCheck 0.11.0 downloaded from its GitHub release and checked against the SHA-256 in the workflow, then `npm run lint:shell` (see "ShellCheck"); then `npm run test:scripts`: the tests of `scripts/ticket.sh` (see [features/0008-ticket-system.md](features/0008-ticket-system.md)), of the runner (see "The runner"), of `scripts/lint-shell.sh`, and of `scripts/agent-review.sh` (see "Agent reviews before a PR"). The cases that need a working `bwrap` are skipped where there isn't one |

And `.github/workflows/pr-title.yml` runs on PRs, including when the title is edited:

| Job | What it does |
|---|---|
| `pr-title` | Checks the PR title with the same commitlint rules as the commit hook, as they are on the base branch |

They're separate workflows so that editing a title only reruns the title check, and can never cancel or replace the code checks of the same commit. In each workflow, a newer push to the same PR cancels that workflow's run in progress.

Security conventions for every workflow in this repo:
- **Least privilege:** the workflow-level `permissions:` is read-only, `contents: read`, or none at all (`{}`). A job that needs more asks for it explicitly. The repo's default workflow permissions should also be read-only: Settings → Actions → General → Workflow permissions → "Read repository contents and packages permissions".
- **Pinned actions:** every action is referenced by its full commit SHA, with the version in a comment, e.g. `actions/checkout@3d3c42e5… # v7.0.1`. A tag like `@v7` can be moved to different code, and a SHA can't. To update one, look up the new release's commit SHA and change both.
- **Untrusted input:** never use `pull_request_target`, which runs fork PRs with secrets. Pass PR data such as titles into scripts through `env:`, never by pasting `${{ … }}` into a `run:` script, where a crafted title could inject commands.
- `actions/checkout` uses `persist-credentials: false`, so later steps can't reuse the token to push.

Check workflow changes with [actionlint](https://github.com/rhysd/actionlint) before pushing:

```bash
podman run --rm -v "$PWD:/repo:Z" -w /repo docker.io/rhysd/actionlint:latest -no-color
```

## ShellCheck

[ShellCheck](https://www.shellcheck.net/) is a static analyser for shell scripts: it reads a script without running it and reports likely bugs, each with a code (`SC2086`, "Double quote to prevent globbing and word splitting") and a wiki page that explains it. `scripts/lint-shell.sh` runs it on every shell script in the repo, wherever it is, and every finding fails it, whatever its severity (`style` included).

- **Setup, once per machine:** ShellCheck **0.11.0**, the version pinned in `scripts/lint-shell.sh` (`SHELLCHECK_VERSION`). On Ubuntu 26.04: `sudo apt install shellcheck && sudo apt-mark hold shellcheck`, so an upgrade can't move it. `bash scripts/lint-shell.sh --version-only` checks it: it prints nothing and exits 0. Without it, every commit is refused (the hook below), with the install command.
- **Where it runs:** first in the root `npm run check` (`npm run lint:shell`, about two seconds); in the pre-commit hook on **every** commit, on the staged content; in CI's `scripts` job; and so in the runner's checks, whose setup check also checks the version (see "The runner").
- **A finding:** fix it, or, if the code is right as it is, disable it on the line before the command, with one code and the reason: `# shellcheck disable=SC2016 # expanded inside the sandbox`. Never a disable for a whole file (one right after the `#!` line, before the first command, covers the whole file) or for the repo.
- **A new version:** change the constant, CI's URL and SHA-256 in `.github/workflows/ci.yml`, and the dev machine's ShellCheck in the same PR, and handle the new findings there.

### The files checked

`scripts/lint-shell.sh` (bash) works on the folder it runs in, the root of a checkout or of the pre-commit hook's snapshot.

**The candidates:**
- **In a checkout** (a `.git` folder or file at the root): `git ls-files -z --cached --others --exclude-standard`, the tracked files and the untracked ones that aren't ignored. So a new script is checked before it's added.
- **In a snapshot** (no `.git`): `find . -name node_modules \( -type d -o -type l \) -prune -o -type f -print0`.
- In both, a candidate is kept only if it's a regular file that isn't reached through a symlink, its own name or a folder on its path: `realpath -e` of it must be exactly the root's `pwd -P` plus its path. A path inside a `node_modules` folder is skipped, even if it's tracked; a file that is itself named `node_modules` isn't.

**The shell files,** among the candidates, are those where any of these holds:
1. the name ends in `.sh` or `.bash`;
2. it's directly in `.husky/`: husky runs every file there with `sh -e`, whatever its first line, so it's always checked, and checked **as `sh`** (`--shell=sh`), whatever its `#!` line or `shell=` directive says;
3. the first line is a `#!` line that runs `sh`, `bash`, `dash`, `ksh`, or `busybox sh`. The program is the last part of the first word's path. If that's `env`, it's the first word after it that isn't an option (`-S`, `-i`, `--`, `-iS`), an option's argument, or an assignment (`NAME=value`). Short options are read left to right: `-u`, `-C`, and `-a` take the rest of the word as their argument if there is any (`-uLC`), or else the next word (`-u LC`), and the long forms `--unset`, `--chdir`, and `--argv0` take the next word; `-S` with more in its word (`-Sbash`) starts its string there. Words are split on spaces and tabs, with the quotes `env -S` reads: `'…'` keeps what's inside, and in `"…"` and outside quotes a backslash keeps the next character, except that `\_` outside quotes ends a word, as a space does. Nothing in the line is evaluated. So `#!/usr/bin/env -S -- bash`, `#!/usr/bin/env -S -u X LC_ALL=C bash`, `#!/usr/bin/env -S FOO='a b' bash`, `#!/usr/bin/env -S bash\_-e`, and `#!/usr/bin/env -S -uLC sh` are shell. (Without `-S`, Linux passes everything after `env` to it as one argument, so only `#!/usr/bin/env bash`, with one word, works that way.) The first line's trailing carriage return, if any, is dropped first.

A `#!` line wins over the name, but not over the place: outside `.husky/`, a file whose `#!` line runs anything else (`#!/bin/zsh`, `#!/usr/bin/env node`) isn't checked, even if it's named `.sh`. A hook with such a line, or with a `bash` one, is still checked as `sh`, so a hook that `sh` can't run fails the check. A file checked by its name or place, with no `#!` line, needs a `# shellcheck shell=sh` (or `bash`, `dash`, `ksh`) line, as the two hooks have; without one, ShellCheck reports `SC2148`.

Never checked: anything under `scripts/test/fixtures/` (test inputs that are wrong on purpose), and anything under `.husky/_/` (husky's own files), by path, even if its ignore file is missing.

**The run:** the names are sorted and de-duplicated (`LC_ALL=C sort -zu`; git lists a path in a merge conflict once per stage), read NUL-separated, and passed as `./<path>`, so a name with a space or a new line works, and one starting with `-` isn't read as an option or as standard input:

```sh
env -u SHELLCHECK_OPTS shellcheck --norc --format=gcc -- ./<path>…              # the hooks' files aside
env -u SHELLCHECK_OPTS shellcheck --norc --format=gcc --shell=sh -- ./.husky/…  # the hooks
```

Each runs only if it has files; the exit status is the larger of the two.

`--norc` and the unset `SHELLCHECK_OPTS` ignore `.shellcheckrc` files and the options variable, so a local setting can't hide a finding that CI reports. `--format=gcc` prints one finding per line, `./<path>:line:col: severity: message [SCnnnn]` (`info` and `style` both print as `note`). There's no `--external-sources`, so ShellCheck reads only the files it's given.

**Exit codes:** ShellCheck's own (0 no findings, 1 findings, 2 to 4 its errors); 0 without running it if no shell file is found; **10** ShellCheck isn't on `PATH` or isn't 0.11.0 (checked first, with `env -u SHELLCHECK_OPTS shellcheck --version`), with `lint-shell: ShellCheck 0.11.0 is required, found <version, or none>. On Ubuntu 26.04: sudo apt install shellcheck && sudo apt-mark hold shellcheck`; **11** the files couldn't be listed (`mktemp`, `git ls-files`, `find`, or the sort failed, `realpath` failed on a regular file, a candidate can't be opened, or a folder on a missing candidate's path exists but can't be searched, which would otherwise look like a deleted file), with `lint-shell: couldn't list the files to check: …`, without running ShellCheck, since a partial list would pass files it never checked; **12** an unknown option, or more than one argument.

### The pre-commit hook's snapshot

The hook checks the tree being committed, not the working tree, so it makes a snapshot of it in a temporary folder on every commit:

```sh
tree=$(git write-tree)
GIT_INDEX_FILE="$tmp/index" git read-tree "$tree"
GIT_INDEX_FILE="$tmp/index" git checkout-index --all --prefix="$snapshot/"
```

`git write-tree` reads the index git is committing, even the temporary one of `git commit -- <paths>`. Exporting through an index of its own, instead of running `checkout-index` on the real index, matters twice: the real index's intent-to-add entries (`git add -N`) would be written as empty files, which aren't in the commit, and its skip-worktree files (a sparse checkout) would be left out, though they are in the commit. Then it prints `pre-commit: running ShellCheck on the staged content` and runs `bash scripts/lint-shell.sh` from the snapshot's root, before the other parts' checks, which use the same snapshot.

### Known gaps

- Workflows' `run:` steps aren't checked here. actionlint runs ShellCheck on them (its image includes ShellCheck), but it's run by hand, and its image isn't pinned.
- A shell script with neither a shell name nor a shell `#!` line, such as a file meant to be sourced, named `env`, isn't found. Give it a `.sh` name and a `# shellcheck shell=` line.
- Shell inside Markdown and the runner's prompts isn't checked.
- Git runs the hook from the working tree, not the staged one: a commit that stages a changed `.husky/pre-commit` runs the working tree's copy. CI still checks the committed hooks.
- `git checkout-index` applies checkout filters and line-ending conversion from `.gitattributes` and `.git/info/attributes`, so the hook's snapshot can differ from the commit's bytes: a local `smudge` filter could hide a finding (probed 2026-11-29; `git archive` does the same). The repo's `.gitattributes` sets no filter and no line-ending conversion: only a merge driver for the two results tables (see "The runner"). CI checks the committed bytes.

## Workflows

### Run the tests

```bash
npm run check                  # repo root: everything below, ShellCheck first
npm run lint:shell             # ShellCheck on every shell script (see "ShellCheck"), about two seconds
npm --prefix server run check  # typecheck + API tests, each on a fresh in-memory database
npm --prefix app run check     # typegen + lint + typecheck
npm run test:scripts           # the tests of the ticket script, the runner, lint-shell.sh, and agent-review.sh (scripts/test/), about three minutes
```

The pre-commit hook runs these automatically on the staged content: ShellCheck on every commit, then the checks for the parts you changed (`server/`, `app/`, `scripts/`; see the README). CI runs them on every PR.

### Development: the app on your phone with live reload

Device setup guides: [a real Android phone](dev-setup-phone.md), or [the Android emulator on Ubuntu](dev-setup-android-studio-ubuntu.md) connected to the remote dev server.

```bash
cd server && npm run dev            # terminal 1: dev server on port 3000
cd app && npx expo start            # terminal 2: scan the QR code with Expo Go
```

### Point the dev app at a different server or server version

1. Start the other server on its own port with its own database. For another version, check out that version in a separate folder first, e.g. with `git worktree add ../test01-v2 <branch>`. Then:
   ```bash
   cd server && PORT=4000 DB_PATH=data/staging.db npm start
   ```
2. Start the app pointed at it:
   ```bash
   cd app && API_URL=http://10.0.0.78:4000 npx expo start
   ```
   Or put `API_URL=...` in `app/.env.local`, which Expo loads on its own. Restart `expo start` after changing it.
3. Check the footer on the screen to confirm which server the app is using.

To try the update-required screen, start a server with `MIN_APP_VERSION=99.0.0`.

### Staging: build and install a staging APK

1. Start the staging server: `cd server && PORT=4000 DB_PATH=data/staging.db npm start`.
2. Build the APK. Its server address is `API_URL` in the `staging` profile of `app/eas.json`.
   ```bash
   cd app && npx eas-cli@latest build -p android --profile staging
   ```
3. Open the build link on the phone, download the APK, and install it. It installs as "Test01 (Staging)", alongside the other variants.

### Production: release

The production host hasn't been chosen yet. It needs to be:
- reachable from the internet over **HTTPS**, e.g. a small cloud server behind a reverse proxy, or a tunnel such as Cloudflare Tunnel or Tailscale Funnel;
- running the server as a service that restarts after a crash or a reboot;
- backed up: a copy of the database file, made while the server is stopped or with SQLite's `.backup`.

Once it exists:
1. **Release.** Merge the open release PR (see [Versioning and releases](#versioning-and-releases)). This tags `server-vX.Y.Z` and `app-vX.Y.Z` for whichever components changed.
2. **Server first.** Check out the `server-vX.Y.Z` tag, test it in staging against a copy of production data, back up the production database, then deploy and restart. Check that `GET /api/v1/meta` reports the new `serverVersion`.
3. **Then the app.** Build from the `app-vX.Y.Z` tag. The release PR already set the version, and EAS raises the Android build number. Set the production `API_URL`, either in the `production` profile's `env` in `app/eas.json` or as an EAS environment variable, then run:
   ```bash
   cd app && npx eas-cli@latest build -p android --profile production
   ```
   Install the APK on the phone. It updates the existing "Test01" app in place.
4. **Only if older apps must stop working,** raise `MIN_APP_VERSION` on the server.

Deploy the server before the app because a new app may rely on new endpoints, while older apps keep working with a newer server, per the compatibility rules above.

## The runner

`scripts/agent-run.sh` builds the next `ready` ticket into a PR, with Claude Code in headless mode, as the GitHub App `JD-cookie-Agent` (`jd-cookie-agent[bot]`), then takes the PR through review rounds with our agent reviewers, CI, and Qodo. The whole design is in [features/0007-agent-runner.md](features/0007-agent-runner.md); this is how to operate it.

- **Setup, once per machine:** the App's key in `~/.config/jd-cookie-agent/app.pem` (mode `600`) and its client ID in `app.env` beside it, Qodo's bot reviews on, and a ruleset on `main` (the spec's "Setup"). The review rounds also need what "Agent reviews before a PR" below needs: `codex`, `claude`, and `opencode` logged in, and `jq` 1.6 or later. Then `scripts/agent-run.sh check` checks the tools, that ShellCheck is the pinned version, that `bwrap` hides a folder and has no network, the key, that a token can be made, that the token can read the repo's activity, and that the review script and its files are beside the runner. It changes nothing.
- **Running it:** the timer runs it every 15 minutes (below). By hand, `scripts/agent-run.sh`, from a login session (it needs `XDG_RUNTIME_DIR`); a run by hand runs your checkout's code, and the lock lets only one run work at a time, the timer's or yours. One run does one step and exits: it builds the next free ticket into a PR, or takes its open PR one step through review. It works in its own clone, `~/.local/share/jd-cookie-agent/repo`, never in your checkout. A build takes up to a few hours: three agent tries of up to 45 minutes, each followed by `npm run check` in a sandbox. A review round can take up to an hour or so: the review run (up to 15 minutes), then up to three agent tries.
- **The review rounds:** while its PR is open, each run waits for CI on the head (and for Qodo, while a `/agentic_review` is less than an hour old and unanswered), then runs a round when there's something new: a head our agents haven't reviewed, a new comment of yours or of Qodo's, or a new CI failure. Each round comments `Agent round N started`, then `Agent round N` with each finding's outcome and a table of the reviewers, pushes its fixes, and replies to your inline comments. When the rounds have nothing left and CI is green, the runner asks Qodo itself, with a `/agentic_review` comment as the App, by the rules in "Code review" below (once the branch is up to date with `main`: one more round merges it first). It records what Qodo did with each request in a comment (`Qodo reviewed …`, `Qodo didn't review …`, or `Qodo didn't answer … within 60 minutes.`), and the next round handles Qodo's findings. Each request starts the round count again. Only your comments and Qodo's reach the runner's agent. Don't push to the branch during a round (between its two comments): the runner drops that round. Don't force-push it. Turn the PR into a draft to pause the runner on it.
- **The timer:** a systemd user timer runs the runner every 15 minutes, from a copy of `origin/main`'s runner, never your branch or your local changes. `scripts/agent-timer.sh` manages it, from your checkout, on any branch:
  - `scripts/agent-timer.sh install`, once per machine, and **again after each merge that changes the runner** (`status` says when): it fetches `origin`, copies `origin/main`'s `scripts/` and `.agents/` to `~/.local/share/jd-cookie-agent/bin/` with `git archive`, runs the copy's `check`, writes the units to `~/.config/systemd/user/`, and starts the timer. The first run starts at once. It needs linger on (`sudo loginctl enable-linger $USER`), or the timer runs only while you're logged in: `scripts/agent-timer.sh check` checks everything `install` needs, and changes nothing.
  - `scripts/agent-timer.sh status`: the next and last run, the last run's result, whether a run is going, the commit the copy was made from, whether `origin/main` has newer runner commits, whether the copy and the units still match that commit, and the last run's log. The journal has each run's output too: `journalctl --user -u jd-cookie-agent`.
  - **What it takes:** one ticket at a time. Once the runner's last PR is merged or closed, the next run claims the next free `ready` ticket, whatever it's about. While one of its PRs waits on you (`needs-help`, a draft, or `Ready for review by the user.`), nothing new starts. **To build a ticket in a session instead,** claim it by name first (`scripts/ticket.sh claim NNNN-<slug> <agent-name>`), or pause the timer.
  - **Pausing it:** `systemctl --user stop jd-cookie-agent.timer`, and `systemctl --user start jd-cookie-agent.timer` to go on (a reboot starts it again; a run that's going finishes). To pause it on one PR only, turn that PR into a draft. **Removing it:** `scripts/agent-timer.sh uninstall` stops it and removes the units and the copy; it leaves the clone, the logs, and the run folders.
  - **What you fix:** after nvm or a reinstall moves a tool, every run fails its setup check until you run `install` again (the units keep `install`'s `PATH`). When Claude's login expires, the run stops with `needs-help`: run `claude auth login`, then remove the label. A run over 5 hours is stopped by systemd, and the next run carries on as after a crash. `install` refuses while a run is going: run it again when `status` says `no run is going`.
- **Following a run:** the script prints its log as it goes, and keeps it in `~/.local/state/jd-cookie-agent/logs/`. Each run's files (the agent's output, the prompts, saved work, and a round's review run with the reviewers' full reports) are in `~/.local/state/jd-cookie-agent/runs/`. Both are kept 30 days, except a run folder with saved work (a `base.txt` in it), which stays until you remove it. Its PRs have the label `agent-run`. The reviewers' reports stay there: the PR gets only each finding's checked outcome.
- **`needs-help`:** the runner stopped for you. Before a PR opens, the PR is a draft whose description says why, where the run's folder is, and how to restore saved work: fix what's needed by hand, then remove the label and mark it ready for review. On an open PR, it's a comment that says the same: fix what's needed, then remove the label, which also starts the round count again (5 rounds, then `needs-help`). The runner does nothing more on the PR while the label is there. Its usage of Claude counts against your own limits: a usage limit also stops it this way, with the reset time.
- **After `Ready for review by the user.`:** both reviews are done. The comment's last line says what Qodo reviewed, or that it didn't (a skip, a notice, or no answer within an hour): merging without Qodo's review is then your call. Merge `main` into the branch first if you want it up to date, then merge or close the PR. A `/agentic_review` you post on the runner's PR counts as one of its two requests. The next run then builds the next ticket. Delete the ticket's branch when you like: until then, it keeps other agents off the ticket.
- **The results tables merge on their own:** `.gitattributes` gives `.agents/skills/*/reviewers.md` git's built-in `union` merge driver, so a merge of `main` keeps both sides' new rows instead of a conflict: the rounds' `git merge origin/main`, and yours too. GitHub's own merge doesn't use the driver: if `main` gains rows after the branch's last merge of it, GitHub shows a conflict there, and the next merge of `main`, the runner's or yours, resolves it.

## Agent reviews before a PR

`scripts/agent-review.sh` reviews a branch's commits since `main` with five agent reviewers at once, on the subscriptions already paid for: Codex, Claude Code, and opencode with each of its candidate models, read-only, in a throwaway clone. The whole design is in [features/0010-agent-pr-reviews.md](features/0010-agent-pr-reviews.md); this is how to use it.

- **Running it:** commit first, then `bash scripts/agent-review.sh` from the repo root (the `next-ticket` skill runs `main`'s copy instead, so a branch can't change its own review) (or `--base <ref>` for a base other than `origin/main`), and leave the checkout alone while it runs. It takes a few minutes, up to about 15, prints a summary, and keeps the reports in `~/.local/state/agent-review/<time>-<pid>/`. The `next-ticket` skill runs it once per PR, before the PR opens, and says what to do on each exit.
- **Needs:** `codex`, `claude`, and `opencode`, logged in (they're the reviewers of every refinement too), and `jq` 1.6 or later. A CLI that's missing or at its limit is listed as `failed`, and the others go on.
- **The findings** are suggestions until checked: the agent that ran it checks each one against the code, and records per reviewer what held up in `.agents/skills/next-ticket/reviewers.md`.
- **Exit 4 or 5** stops for you: something was written in the clone or your checkout during the run (the summary names it: a reviewer, or something else that changed the checkout), or `main`'s opencode permissions aren't read-only. Ctrl+C stops the reviewers and removes the clone.

## Code review

A PR gets two reviews before the user merges it: our agents' review before it opens ("Agent reviews before a PR", above), then one by Qodo, asked for once it's ready.

- **Qodo reviews only when asked.** `.pr_agent.toml`, at the repo root, sets Qodo's trigger for this repo, and wins over the Qodo portal's settings. On a PR's open, Qodo posts only its summary (`pr_commands = ["/agentic_describe"]`), and nothing on a push (`handle_push_trigger = false`). A PR comment whose text is exactly `/agentic_review` asks for a review, whatever the trigger setting. Before this, Qodo reviewed every push, and each fix for one of its findings started another review (PR #22 was reviewed 9 times).
- **Who asks, and when:** whoever opens the PR, once it's ready: CI done and green on its head, and the branch up to date with `main`. For a ticket built with `next-ticket`, our agents' review must be done first too, and the skill's step 4 has the exact steps: the request count, the windows that tie each of Qodo's results to one request, and what's recorded in the ticket doc. For other PRs, our agents' review first is recommended, not required. The runner asks for its own PRs, by the same rules, once its review rounds have nothing left (see "The runner"); a session doesn't ask there. `refine-ticket`'s ready PRs (docs only) don't ask, and release-please's PRs aren't reviewed (Qodo skips that App's PRs).
- **One review, or two at most.** Qodo's findings are fixed or answered. It's asked a second, last time only if code outside `docs/` changed after the commit it reviewed, whether the change fixes a finding or not. That commit is the one its review comment's `<!-- https://github.com/JD-cookie/Test01/commit/<sha> -->` marker named when the answer came, recorded then: Qodo rewrites that marker on every push and at the merge, without a new review (PR #33). A session records it in the ticket doc, as `next-ticket` step 4 says; the runner in its Qodo record on the PR. What a merge of `main` brings doesn't count: the test compares the PR's head with Git's own merge of the reviewed commit and that `main` (`git merge-tree --write-tree`), and a conflict in that merge outside `docs/` asks. Never a third request: the second review's fixes aren't reviewed by Qodo again.
- **When Qodo doesn't review:** a skip ("the change was judged trivial"), a notice (`<!-- qodo:billing-blocked -->`, "reviews are paused"), or no answer within an hour goes to the user, who decides whether the PR merges without Qodo's review. Nobody asks again on their own. On the runner's PRs, its `Ready for review by the user.` says so.
- **Known gaps:** anyone who can comment on the PR can ask (the repo is public): a stranger's request costs a review, and counts toward the two, so the builder tells the user about any request from another login and posts nothing until they decide. On the runner's PRs, another login's request isn't counted and doesn't hold the runner, which only logs it: stopping for each would let anyone stop it. A branch can change `.pr_agent.toml`, say to turn automatic reviews back on: that costs reviews, not safety, and shows in the PR's diff. Which branch's copy Qodo reads, the PR's or `main`'s, isn't stated in its docs; ticket 0012's Delivery and review section records what its PR showed.

## Known gaps and caveats

- **No EAS build yet.** The dev app has run on a phone in Expo Go, but no EAS build has run and no APK has been installed. The variant config and cleartext setting have only been checked with `expo config` and a local bundle export. Remote versioning (`appVersionSource: remote`) starts the Android build number at 1 on the first build.
- **Build environment variables.** Expo's docs don't spell out how the `env` block in `eas.json` interacts with environment variables set on the EAS dashboard. Check the footer of the first staging build to confirm it uses the expected server.
- **The staging server address is this machine's LAN IP** (`10.0.0.78`). If that IP changes, update `app/eas.json` and rebuild.
- **iOS:** the variants already have bundle IDs, but there's no iOS build profile yet. Installing on an iPhone needs an Apple Developer account.
- **Over-the-air updates** (EAS Update) aren't set up. Every app change needs a new APK.
- **`app/.npmrc` sets `legacy-peer-deps=true`.** It works around a peer-dependency conflict in Expo SDK 58 between `react-dom` 19.3.1 and the pinned `react` 19.3.0. Remove it once the SDK moves to a newer `react`.

## Changes

- Changes before ticket 0006 aren't listed here: git has them.
- 0006: Keep the spec separate from the ticket history ([ticket](tickets/0006-spec-and-tickets.md))
- 0007: A runner that builds a ready ticket into a PR ([ticket](tickets/0007-agent-runner.md))
- 0008: Mark a blocked ticket `ready` before its blockers are built ([ticket](tickets/0008-ready-before-blockers.md))
- 0011: Check the shell scripts with ShellCheck ([ticket](tickets/0011-shellcheck.md))
- 0010: Agent reviews of a PR on our subscriptions ([ticket](tickets/0010-agent-pr-reviews.md))
- 0012: Ask Qodo once per PR ([ticket](tickets/0012-qodo-once-per-pr.md))
- 0013: The runner reviews its PRs with our agents ([ticket](tickets/0013-agent-review-rounds.md))
- 0014: The runner asks Qodo to review its PRs ([ticket](tickets/0014-agent-asks-qodo.md))
- 0015: Start the runner on a timer ([ticket](tickets/0015-agent-timer.md))
- 0004: Delete expired session rows ([ticket](tickets/0004-delete-expired-sessions.md))
