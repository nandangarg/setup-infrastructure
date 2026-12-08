# setup-infra

[bootstrap-infra.sh](bootstrap-infra.sh) provisions the infrastructure for a Next.js project:
a **Turso** database, a **Clerk** auth application, and a **Vercel** project with
production environment variables. Each service can be run on its own or all together.

## Where to run it

This repo only holds the generic script. **Run it from inside the target project's repo**, the one that has (or will have) the `.env.local` file, `package.json` and `db:migrate` script. Clone this repo anywhere and call the script by path:

```bash
cd ~/code/my-app                                   # the target project repo
~/code/setup-infrastructure/bootstrap-infra.sh turso my-app
```

The script uses your current directory to find the target repo (`git rev-parse --show-toplevel`), then works from that repo's root. So the env files, the gitignore check, the `origin` remote, `npm run db:migrate` and the Vercel link all refer to the **target** repo, never to this one. The target repo must be gitignoring `.env.local` (or whichever file you set).

## Detailed docs

- [docs/running.md](docs/running.md): step-by-step guide, including apps in a subfolder such as `web/`
- [docs/troubleshooting.md](docs/troubleshooting.md): known errors and fixes

## Usage

In the examples below, `./bootstrap-infra.sh` stands for the full path to the script.

```bash
./bootstrap-infra.sh [step ...] [project-name]
```

| Step     | What it does                                                        |
|----------|---------------------------------------------------------------------|
| `turso`  | Create/reuse DB, write creds to `$TURSO_ENV_FILE`, optional migrate |
| `clerk`  | Create + link Clerk app, pull dev keys into `$LOCAL_ENV_FILE`       |
| `vercel` | Link project, connect git, set Production env vars, optional deploy |
| `all`    | All three, in order (default when no step is given)                 |

Steps can be combined (`turso vercel`) and always execute in the order turso → clerk → vercel.
If the project name is omitted you are prompted for it (lowercase letters, digits, hyphens; 2–41 chars).

```bash
./bootstrap-infra.sh demo-portal                 # everything (same as before)
./bootstrap-infra.sh turso demo-portal           # Turso only
./bootstrap-infra.sh clerk demo-portal           # Clerk only
./bootstrap-infra.sh vercel demo-portal          # Vercel only
DRY_RUN=1 ./bootstrap-infra.sh all demo-portal   # print actions, change nothing
./bootstrap-infra.sh --help
```

### Environment variables

| Variable         | Default                | Purpose                                         |
|------------------|------------------------|-------------------------------------------------|
| `DRY_RUN`        | `0`                    | `1` prints actions without executing them       |
| `LOCAL_ENV_FILE` | `.env.local`           | Where Clerk **development** keys go             |
| `TURSO_ENV_FILE` | `$LOCAL_ENV_FILE`      | Where Turso credentials go                      |
| `CLERK_VERCEL_KEYS` | `prod`              | `dev` pushes the dev keys from `$LOCAL_ENV_FILE` to Vercel Production instead of prompting for `pk_live_*` |
| `VERCEL_FRAMEWORK` | `nextjs`             | Vercel framework preset to set (empty = leave unchanged) |
| `VERCEL_ROOT_DIR`| dir of `$LOCAL_ENV_FILE` | Vercel Root Directory (`.` = repo root, nothing set) |

## Prerequisites

Run from inside the project's git repo (the script `cd`s to the repo root). Required CLIs
are checked only for the steps you select:

- `turso` — `brew install tursodatabase/tap/turso`
- `clerk` — `npm install -g clerk`
- `vercel` — `npm install -g vercel@latest`
- `npm` (Node.js) — used for `npm run db:migrate`

Additional preflight checks:
- Files that receive secrets (`$TURSO_ENV_FILE` for `turso`, `$LOCAL_ENV_FILE` for `clerk`) must be **gitignored**, otherwise the script aborts.
- The `vercel` step requires a git `origin` remote.

## What each step does

### `turso`
1. Signs in (`turso auth login`) if needed.
2. Creates database `<project-name>`, or reuses it if it already exists.
3. Fetches the DB URL and creates an auth token.
4. Writes `TURSO_DATABASE_URL` and `TURSO_AUTH_TOKEN` to `$TURSO_ENV_FILE` (mode 600, default `.env.local`).
5. Asks whether to run `npm run db:migrate` against the new DB, loading the creds from `$TURSO_ENV_FILE`.

### `clerk`
Interactive; follow the CLI prompts.
1. `clerk auth login`
2. `clerk apps create "<project-name>"`
3. `clerk link`
4. `clerk env pull --print` (run from the env file's folder); the script writes `NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY` and `CLERK_SECRET_KEY` into `$LOCAL_ENV_FILE` itself.
5. If the CLI doesn't return both keys, prompts you to paste them (secret input hidden).

### `vercel`
1. Loads Turso creds from the `turso` step of the same run, otherwise from `$TURSO_ENV_FILE`. If neither exists it aborts and tells you to run the `turso` step first.
2. Signs in (`vercel login`) if needed, then `vercel link --yes --project <name>`, sets the project's Root Directory to `$VERCEL_ROOT_DIR` via `vercel api` (skipped when it is `.`), and runs `vercel git connect`.
3. Sets `TURSO_DATABASE_URL` and `TURSO_AUTH_TOKEN` in the Vercel **Production** environment (existing values are removed and replaced; values are piped via stdin). `TURSO_AUTH_TOKEN` is stored as **Sensitive** (unreadable after saving); the URL is normal config.
4. Prompts for **production** Clerk keys (`pk_live_*` / secret key) and sets them in Production (`CLERK_SECRET_KEY` as **Sensitive**, the publishable key as normal config since it's public by design). Leaving the publishable key blank skips this; the deployed app will then not authenticate. A warning is shown if the key isn't `pk_live_*`.
5. Asks whether to run `vercel deploy --prod`.

## Policies baked into the script

- **Turso and Clerk dev keys both live in `.env.local`.** Because `next dev` reads `.env.local`, local development will use the Turso database created here (not `local-dev.db`). If it holds real data, be careful running dev/migrations locally. To keep Turso creds out of dev, set `TURSO_ENV_FILE=.env.production.local`.
- **Clerk dev keys stay local by default; Vercel gets production keys only.** Dev keys are pushed only with an explicit `CLERK_VERCEL_KEYS=dev`.
- **Production only.** Nothing is set for Vercel's Preview environment (previews are disabled by policy).
- **Secrets are never echoed or passed as command-line arguments** (stdin / hidden prompts / files with mode 600).
- Deploys and migrations always require an explicit `y` confirmation.

## Notes and caveats

- Clerk CLI flags for `apps create`, `link` and `env pull` aren't fully documented, so those run interactively; check `clerk <cmd> --help` if behaviour differs.
- Re-running is safe: the Turso DB is reused, env files are updated in place (one line per key), and Vercel env vars are replaced.
- Each `turso` run creates a **new Turso auth token**; re-run `vercel` afterwards (or `turso vercel` together) so Vercel Production gets the newest one.
- In `DRY_RUN=1` mode no CLIs are required and placeholder credentials are used.
- The `vercel` step alone with `DRY_RUN=1` works without any existing creds.
