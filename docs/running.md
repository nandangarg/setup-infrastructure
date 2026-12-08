# Running the bootstrap script

This guide walks through provisioning **Turso + Clerk + Vercel** for a Next.js project with
[bootstrap-infra.sh](../bootstrap-infra.sh). For a variable reference see the [README](../README.md).

## 1. Prerequisites

| Tool | Install | Needed for |
|------|---------|-----------|
| Node.js / npm | https://nodejs.org | all (migrations, CLIs) |
| `turso` | `brew install tursodatabase/tap/turso` | `turso` step |
| `clerk` | `npm install -g clerk` | `clerk` step |
| `vercel` (v56+, needs `vercel api`) | `npm install -g vercel@latest` | `vercel` step |

You also need accounts on Turso, Clerk and Vercel, and the **target project** must:

- be a git repo with an `origin` remote (needed by the `vercel` step);
- gitignore the env file that will receive secrets (e.g. `web/.env.local`), or the script aborts;
- have an `npm run db:migrate` script if you want the optional migration.

## 2. Run it from the target repo

The script finds the repo from your **current directory** (`git rev-parse --show-toplevel`) and works
from the repo root. Never run it from inside `setup-infra` itself.

```bash
cd ~/code/my-app
~/Documents/code/accion/setup-infra/bootstrap-infra.sh <steps> <project-name>
```

- Steps: `turso`, `clerk`, `vercel`, `all`. They can be combined and always run in that order.
- Project name: lowercase letters, digits, hyphens (2–41 chars). It becomes the Turso DB name, the
  Clerk app name and the Vercel project name. Omit it to be prompted.

## 3. Choose the layout

### A. App at the repo root

No variables needed:

```bash
~/.../bootstrap-infra.sh all my-app
```

Env file: `.env.local` at the root. Vercel Root Directory: not set.

### B. App in a subfolder (e.g. `web/`)

Set `LOCAL_ENV_FILE`. One variable drives everything:

| Thing | Value derived from `LOCAL_ENV_FILE=web/.env.local` |
|-------|------|
| Clerk keys written to | `web/.env.local` |
| Turso creds written to (`TURSO_ENV_FILE`) | `web/.env.local` |
| `clerk link` / `clerk env pull` run in | `web/` |
| `npm run db:migrate` runs in | `web/` |
| Vercel Root Directory (`VERCEL_ROOT_DIR`) | `web` |

```bash
LOCAL_ENV_FILE=web/.env.local \
  ~/.../bootstrap-infra.sh all my-app
```

Override individually with `TURSO_ENV_FILE=...` or `VERCEL_ROOT_DIR=...` if needed.

## 4. Recommended sequence

Always do a dry run first. It prints every action and changes nothing:

```bash
DRY_RUN=1 LOCAL_ENV_FILE=web/.env.local ~/.../bootstrap-infra.sh all my-app
```

Then run the steps one at a time so you can check each result:

```bash
export LOCAL_ENV_FILE=web/.env.local        # reuse for the commands below
S=~/Documents/code/accion/setup-infra/bootstrap-infra.sh

$S turso  my-app
$S clerk  my-app
CLERK_VERCEL_KEYS=dev $S vercel my-app      # or omit the variable for production Clerk keys
```

### Step 1: `turso`

1. Signs in if needed (browser opens).
2. Creates DB `my-app`, or reuses it if it exists.
3. Writes `TURSO_DATABASE_URL` and `TURSO_AUTH_TOKEN` to the env file (mode 600).
4. Asks `Apply schema migrations ... now?`. Answer `y` to run `npm run db:migrate` against the new DB.

Each run creates a **new auth token**. After re-running `turso`, re-run `vercel` so Production gets it.

### Step 2: `clerk`

1. `clerk auth login`.
2. `clerk apps create "my-app"`.
3. `clerk link`: pick the app if prompted.
4. Keys are pulled and written as `NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY` (`pk_test_...`) and
   `CLERK_SECRET_KEY` (`sk_test_...`) into the env file.

If the CLI returns no keys you are prompted to paste them from the Clerk dashboard (secret input is hidden).

### Step 3: `vercel`

1. Reads the Turso creds from the env file. Aborts if missing (run `turso` first).
2. `vercel login` if needed, then `vercel link --yes --project my-app`.
3. Sets the project's **Root Directory** via `vercel api` (skipped for `.`).
4. `vercel git connect` (a non-zero exit such as "already connected" is tolerated).
5. Sets `TURSO_DATABASE_URL` (plain) and `TURSO_AUTH_TOKEN` (Sensitive) in **Production** only.
6. Clerk keys, one of two modes:
   - **Default (production keys):** prompts for `pk_live_...` and the secret key. They come from a
     production Clerk instance (`clerk deploy`, which needs a domain and DNS). Blank skips them, and the deployed
     app then cannot authenticate.
   - **`CLERK_VERCEL_KEYS=dev`:** pushes the dev keys from the env file to Production, with a warning.
     Fine for demos and internal tools. Expect the Clerk "Development mode" banner and lower limits, and add
     your Vercel domain to the dev instance's allowed origins if sign-in fails.
7. Asks `Deploy to PRODUCTION now?`. Answer `y` for `vercel deploy --prod`, or deploy later.

## 5. Verify

```bash
cat web/.env.local | cut -d= -f1          # key names only; never print values
vercel env ls production                  # TURSO_* and CLERK_* present
vercel project inspect my-app             # Root Directory = web
```

Then open the production URL and sign in.

## 6. Re-running and cleanup

- Safe to re-run: the DB is reused, env files are updated in place, Vercel vars are replaced.
- `clerk apps create` may fail if an app with that name exists. Skip the `clerk` step and run only
  `clerk link` in the app folder.
- Stray files from a wrong first run (e.g. a root `.env.local`, or a `.clerk` folder in the wrong place)
  can be deleted. They are gitignored but worth removing.

## 7. Safety notes

- Secrets are never echoed and never passed as command-line arguments.
- Only the **Production** Vercel environment is touched (Preview is intentionally left empty).
- Local `next dev` reads `web/.env.local`, so local dev will use the Turso DB created here. To avoid that, set
  `TURSO_ENV_FILE=web/.env.production.local` (gitignored).
