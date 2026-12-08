# Troubleshooting

| Symptom | Cause | Fix |
|---------|-------|-----|
| `error: missing required argument 'name'` from Clerk | Older script called `clerk apps create` with no name | Use the current script; it runs `clerk apps create "<name>"` |
| Clerk wrote `CLERK_PUBLISHABLE_KEY` in the repo root | `clerk env pull` auto-detects file and variable names | Current script uses `--print` and writes `NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY` to `$LOCAL_ENV_FILE`. Delete the stray root file |
| `ERROR: <file> is not gitignored` | Safety check before writing secrets | Add the file to the target repo's `.gitignore` |
| `ERROR: Run inside the git repo.` | Not run from the target repo | `cd` into it first |
| `No Turso credentials in <file>` | `vercel` step can't find them | Run the `turso` step first, or set `LOCAL_ENV_FILE`/`TURSO_ENV_FILE` to the right file |
| `Could not set Root Directory` | `vercel api` failed (old CLI, wrong team/scope, no access) | `npm i -g vercel@latest`, check `vercel whoami`, or set Project Settings > Root Directory manually |
| Vercel build fails: no `package.json` / Next.js not found | Root Directory not `web` | Set `LOCAL_ENV_FILE=web/.env.local` or `VERCEL_ROOT_DIR=web` and re-run `vercel` |
| `db:migrate` not found | Migration runs in the env file's folder | Ensure that folder's `package.json` has the script |
| Deployed site returns `404 NOT_FOUND`, build log looks fine, `vercel project inspect` shows Framework Preset **Other** | Project was created before Root Directory was set, so Next.js wasn't detected | Set framework: `vercel api -X PATCH /v9/projects/<name> -f framework=nextjs`, then `vercel deploy --prod` (current script does this automatically) |
| Deployed site doesn't authenticate | Clerk keys skipped | Re-run with `CLERK_VERCEL_KEYS=dev` or paste production keys |
| Sign-in fails on the Vercel domain with dev keys | Domain not allowed on the dev instance | Add the domain in the Clerk dashboard |
| Vercel CLI stops at `Please select a Project` and env vars are missing | Repo-level link (`.vercel/repo.json`) only resolves the project from the app folder (`web/`); `vercel env add` also swallowed piped values | Current script runs Vercel commands from the app folder and sets env vars through the API |
| Vercel still uses an old Turso token | `turso` step minted a new token | Re-run the `vercel` step |
| `clerk apps create` fails: name exists | App created by an earlier attempt | Run `clerk link` in the app folder instead of the full step |
| `vercel git connect` warning | Repo already connected | Harmless; the script continues |

Preview anything with `DRY_RUN=1` before running for real.
