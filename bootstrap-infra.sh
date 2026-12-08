#!/usr/bin/env bash
# Infra bootstrap: Turso DB + Clerk app + local env files + Vercel link/env/deploy.
# Each service can be run on its own, or all together.
#
# Usage:  ./bootstrap-infra.sh [step ...] [project-name]
#   steps:  turso | clerk | vercel | all   (default: all; several may be combined)
#
#   ./bootstrap-infra.sh demo-portal               # all steps (backward compatible)
#   ./bootstrap-infra.sh turso demo-portal         # only Turso
#   ./bootstrap-infra.sh clerk                     # only Clerk (prompts for name)
#   ./bootstrap-infra.sh vercel demo-portal        # only Vercel (needs Turso creds in $TURSO_ENV_FILE)
#   ./bootstrap-infra.sh turso vercel demo-portal  # a subset
#   DRY_RUN=1 ./bootstrap-infra.sh all demo-portal # prints actions, changes nothing
#
# App in a subfolder (e.g. web/): set LOCAL_ENV_FILE=web/.env.local. That also sets Turso's env file and
# the Vercel Root Directory (override the latter with VERCEL_ROOT_DIR=...).
# Vercel framework preset defaults to nextjs (VERCEL_FRAMEWORK=other/empty to change/skip).
# Using Clerk dev keys on Vercel Production: CLERK_VERCEL_KEYS=dev (default: prompt for pk_live keys).
#
# Policy:
#   - Turso creds and Clerk development keys both go to .env.local (gitignored). NOTE: `next dev`
#     reads .env.local, so local dev will use the Turso DB created here, not local-dev.db.
#     Turso creds are pushed to Vercel's *Production* environment only.
#   - Vercel gets Clerk *production* keys that you paste in. Dev keys only with CLERK_VERCEL_KEYS=dev.
# Secrets are never echoed and never passed as command-line arguments.
#
# NOTE: Clerk CLI flags for `apps create` / `link` / `env pull` are not fully documented,
# so those steps run interactively; check `clerk <cmd> --help` if a step behaves differently.
# See README.md for full documentation.

set -euo pipefail

DRY_RUN="${DRY_RUN:-0}"
LOCAL_ENV_FILE="${LOCAL_ENV_FILE:-.env.local}"
TURSO_ENV_FILE="${TURSO_ENV_FILE:-$LOCAL_ENV_FILE}"
# Vercel Root Directory of the app inside the repo. Default: the folder of LOCAL_ENV_FILE ("." = repo root).
VERCEL_ROOT_DIR="${VERCEL_ROOT_DIR:-$(dirname "$LOCAL_ENV_FILE")}"

say()  { printf '\n==> %s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
run()  { if [ "$DRY_RUN" = 1 ]; then printf '[dry-run] %s\n' "$*"; else "$@"; fi; }
confirm() { # confirm "question"  -> returns 0 on yes
  local a; read -r -p "$1 [y/N] " a; [[ "$a" =~ ^[Yy]$ ]]
}

usage() { sed -n '2,23p' "$0" | sed 's/^# \{0,1\}//'; }

# Insert or replace KEY=VALUE in FILE (value never printed). File is created 600.
set_env() {
  local file="$1" key="$2" value="$3" tmp
  if [ "$DRY_RUN" = 1 ]; then printf '[dry-run] set %s in %s\n' "$key" "$file"; return; fi
  [ -f "$file" ] || { : > "$file"; chmod 600 "$file"; }
  tmp="$(mktemp)"
  grep -v "^${key}=" "$file" > "$tmp" || true
  printf '%s=%s\n' "$key" "$value" >> "$tmp"
  cat "$tmp" > "$file"; rm -f "$tmp"
}

# Read KEY from a specific file (empty if missing). Strips surrounding double quotes.
read_key() {
  local file="$1" key="$2" v
  [ -f "$file" ] || return 0
  v="$(grep -E "^${key}=" "$file" | tail -n1 | cut -d= -f2- || true)"
  v="${v%\"}"; v="${v#\"}"
  printf '%s' "$v"
}

# Read KEY from the first local env file that defines it (empty if none).
get_env() {
  local key="$1" f v
  for f in "$LOCAL_ENV_FILE" .env.local; do
    v="$(read_key "$f" "$key")"
    [ -n "$v" ] && { printf '%s' "$v"; return; }
  done
  return 0
}

need() { command -v "$1" >/dev/null 2>&1 || die "'$1' not found. $2"; }

require_ignored() { git check-ignore -q "$1" || die "$1 is not gitignored; refusing to write secrets to it."; }

# ---------- Argument parsing ----------
STEPS=()
NAME=""
for arg in "$@"; do
  case "$arg" in
    -h|--help|help) usage; exit 0 ;;
    turso|clerk|vercel) STEPS+=("$arg") ;;
    all) STEPS+=(turso clerk vercel) ;;
    *) [ -z "$NAME" ] || die "Unexpected argument '$arg' (project name already '$NAME')."; NAME="$arg" ;;
  esac
done
[ ${#STEPS[@]} -gt 0 ] || STEPS=(turso clerk vercel)

want() { local s; for s in "${STEPS[@]}"; do [ "$s" = "$1" ] && return 0; done; return 1; }

# ---------- 0. Preflight ----------
cd "$(git rev-parse --show-toplevel 2>/dev/null)" || die "Run inside the git repo."
if [ "$DRY_RUN" != 1 ]; then
  need npm "Install Node.js."
  want turso  && need turso  "Install: brew install tursodatabase/tap/turso"
  want clerk  && need clerk  "Install: npm install -g clerk"
  want vercel && need vercel "Install: npm install -g vercel@latest"
fi
if want vercel; then
  git remote get-url origin >/dev/null 2>&1 || die "No git 'origin' remote; add one before linking Vercel."
fi
want turso && require_ignored "$TURSO_ENV_FILE"
want clerk && require_ignored "$LOCAL_ENV_FILE"

# ---------- 1. Project name ----------
[ -n "$NAME" ] || read -r -p "Project name (lowercase letters, digits, hyphens): " NAME
[[ "$NAME" =~ ^[a-z0-9][a-z0-9-]{1,40}$ ]] || die "Invalid name '$NAME'."
say "Project: $NAME  (steps: ${STEPS[*]}; dry-run: $DRY_RUN)"

TURSO_URL=""; TURSO_TOKEN=""

# ---------- 2. Turso ----------
step_turso() {
  say "Turso"
  if [ "$DRY_RUN" = 1 ]; then echo "[dry-run] turso auth login (if not signed in)"
  elif ! turso auth whoami >/dev/null 2>&1; then turso auth login; fi
  if [ "$DRY_RUN" != 1 ] && turso db show "$NAME" >/dev/null 2>&1; then
    echo "Database '$NAME' already exists; reusing it."
  else
    run turso db create "$NAME"
  fi
  if [ "$DRY_RUN" = 1 ]; then TURSO_URL="libsql://dry-run.example"; TURSO_TOKEN="dry-run-token"
  else
    TURSO_URL="$(turso db show "$NAME" --url)"
    TURSO_TOKEN="$(turso db tokens create "$NAME")"
  fi
  set_env "$TURSO_ENV_FILE" TURSO_DATABASE_URL "$TURSO_URL"
  set_env "$TURSO_ENV_FILE" TURSO_AUTH_TOKEN   "$TURSO_TOKEN"
  echo "Turso credentials written to $TURSO_ENV_FILE."

  if confirm "Apply schema migrations to the NEW Turso DB now (npm run db:migrate)?"; then
    if [ "$DRY_RUN" = 1 ]; then echo "[dry-run] TURSO_* from $TURSO_ENV_FILE -> npm run db:migrate"
    else ( set -a; . "./$TURSO_ENV_FILE"; set +a; cd "$(dirname "$TURSO_ENV_FILE")" && npm run db:migrate ); fi
  fi
}

# ---------- 3. Clerk ----------
step_clerk() {
  say "Clerk (interactive; follow the CLI prompts)"
  run clerk auth login
  echo "Creating the Clerk application: $NAME"
  run clerk apps create "$NAME"
  # Link from the env file's directory (e.g. web/) so the Clerk project link lands in the app.
  local envdir; envdir="$(dirname "$LOCAL_ENV_FILE")"
  if [ "$DRY_RUN" = 1 ]; then
    echo "[dry-run] (cd $envdir && clerk link)"
    echo "[dry-run] (cd $envdir && clerk env pull --print) -> NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY + CLERK_SECRET_KEY in $LOCAL_ENV_FILE"
  else
    ( cd "$envdir" && clerk link )
    # --print avoids the CLI's auto-detected file/variable names (it writes CLERK_PUBLISHABLE_KEY
    # into the repo root); we write the Next.js names into $LOCAL_ENV_FILE ourselves.
    local out pk sk
    out="$(cd "$envdir" && clerk env pull --print)" || out=""
    pk="$(printf '%s\n' "$out" | grep -E '^(NEXT_PUBLIC_)?CLERK_PUBLISHABLE_KEY=' | tail -n1 | cut -d= -f2- || true)"
    sk="$(printf '%s\n' "$out" | grep -E '^CLERK_SECRET_KEY=' | tail -n1 | cut -d= -f2- || true)"
    pk="${pk%\"}"; pk="${pk#\"}"; sk="${sk%\"}"; sk="${sk#\"}"
    if [ -n "$pk" ] && [ -n "$sk" ]; then
      set_env "$LOCAL_ENV_FILE" NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY "$pk"
      set_env "$LOCAL_ENV_FILE" CLERK_SECRET_KEY "$sk"
    else
      warn "'clerk env pull --print' did not return both Clerk keys."
      warn "Paste them from the Clerk dashboard (input hidden)."
      read -r -p "NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY: " pk
      read -r -s -p "CLERK_SECRET_KEY: " sk; echo
      set_env "$LOCAL_ENV_FILE" NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY "$pk"
      set_env "$LOCAL_ENV_FILE" CLERK_SECRET_KEY "$sk"
    fi
  fi
  echo "Local Clerk dev keys are in place."
}

# ---------- 4. Vercel ----------
vercel_env() { # vercel_env KEY VALUE [secret|config]  -> Production only
  # secret = stored as Sensitive (value unreadable after saving); config = plain, readable.
  # Uses the REST API by project name (upsert) instead of `vercel env add`: that command needs a
  # working local project link, otherwise it stops at an interactive project picker that swallows
  # the piped value. The JSON body goes over stdin, so the secret is never a command-line argument.
  local key="$1" value="$2" kind="${3:-config}" type="plain"
  [ "$kind" = secret ] && type="sensitive"
  if [ "$DRY_RUN" = 1 ]; then printf '[dry-run] vercel api POST /v10/projects/%s/env (upsert) %s production %s\n' "$NAME" "$key" "$type"; return; fi
  K="$key" V="$value" T="$type" python3 -c '
import json, os
print(json.dumps({"key": os.environ["K"], "value": os.environ["V"],
                  "type": os.environ["T"], "target": ["production"]}))' \
    | vercel api -X POST "/v10/projects/$NAME/env?upsert=true" --input - --silent \
    || die "Failed to set $key in Vercel Production."
  echo "  set $key (Production, $kind)"
}

step_vercel() {
  say "Vercel"
  # Turso creds: from this run's turso step, else from $TURSO_ENV_FILE.
  if [ -z "$TURSO_URL" ] || [ -z "$TURSO_TOKEN" ]; then
    TURSO_URL="$(read_key "$TURSO_ENV_FILE" TURSO_DATABASE_URL)"
    TURSO_TOKEN="$(read_key "$TURSO_ENV_FILE" TURSO_AUTH_TOKEN)"
  fi
  if [ "$DRY_RUN" != 1 ] && { [ -z "$TURSO_URL" ] || [ -z "$TURSO_TOKEN" ]; }; then
    die "No Turso credentials in $TURSO_ENV_FILE. Run './bootstrap-infra.sh turso $NAME' first."
  fi
  [ "$DRY_RUN" != 1 ] || { TURSO_URL="${TURSO_URL:-libsql://dry-run.example}"; TURSO_TOKEN="${TURSO_TOKEN:-dry-run-token}"; }

  if [ "$DRY_RUN" = 1 ]; then echo "[dry-run] vercel login (if not signed in)"
  elif ! vercel whoami >/dev/null 2>&1; then vercel login; fi
  # Run project-scoped CLI commands from the app folder: with a repo-level link (.vercel/repo.json)
  # the CLI only resolves the project from its directory, and otherwise stops at a project picker.
  local appdir="${VERCEL_ROOT_DIR#./}"; appdir="${appdir%/}"; [ -n "$appdir" ] || appdir="."
  [ "$DRY_RUN" = 1 ] || [ -d "$appdir" ] || die "App folder '$appdir' not found in the repo."
  vcli() { if [ "$DRY_RUN" = 1 ]; then run "$@"; else ( cd "$appdir" && "$@" ); fi; }
  vcli vercel link --yes --project "$NAME"
  # Root Directory has no CLI flag; set it through the API. Also set the framework: the project is
  # created before Root Directory is known, so detection runs at the repo root, finds no Next.js and
  # leaves the preset as "Other" (build succeeds but every route 404s).
  local rootdir="${VERCEL_ROOT_DIR#./}"; rootdir="${rootdir%/}"
  local fw="${VERCEL_FRAMEWORK-nextjs}" fields=()
  [ -n "$rootdir" ] && [ "$rootdir" != "." ] && fields+=(-f "rootDirectory=$rootdir")
  [ -n "$fw" ] && fields+=(-f "framework=$fw")
  if [ ${#fields[@]} -gt 0 ]; then
    echo "Setting Vercel project settings (root directory: ${rootdir:-.}, framework: ${fw:-unchanged})"
    run vercel api -X PATCH "/v9/projects/$NAME" "${fields[@]}" --silent \
      || die "Could not set project settings. Set Root Directory and Framework Preset (Next.js) in Project Settings."
  fi
  # Connects this repo's 'origin' to the Vercel project. Not fatal: it can exit non-zero when
  # the repo is already connected, and that must not stop the env-var push below.
  vcli vercel git connect || warn "'vercel git connect' returned non-zero (often 'already connected'); continuing."

  vercel_env TURSO_DATABASE_URL "$TURSO_URL"   config
  vercel_env TURSO_AUTH_TOKEN   "$TURSO_TOKEN" secret

  echo
  if [ "${CLERK_VERCEL_KEYS:-prod}" = dev ]; then
    # Explicit opt-in: reuse the Clerk DEVELOPMENT keys (pk_test_/sk_test_) from the local env file.
    warn "CLERK_VERCEL_KEYS=dev: pushing Clerk DEVELOPMENT keys to Vercel Production."
    local DEV_PK DEV_SK
    DEV_PK="$(get_env NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY)"; DEV_SK="$(get_env CLERK_SECRET_KEY)"
    if [ "$DRY_RUN" = 1 ]; then DEV_PK="${DEV_PK:-pk_test_dry}"; DEV_SK="${DEV_SK:-sk_test_dry}"; fi
    [ -n "$DEV_PK" ] && [ -n "$DEV_SK" ] || die "No Clerk keys in $LOCAL_ENV_FILE. Run './bootstrap-infra.sh clerk $NAME' first."
    vercel_env NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY "$DEV_PK" config
    vercel_env CLERK_SECRET_KEY "$DEV_SK" secret
  else
    echo "Clerk keys for Vercel Production must come from a PRODUCTION Clerk instance"
    echo "(run 'clerk deploy' for your domain/DNS, then 'clerk env pull --print')."
    echo "To use your dev instance instead, re-run with CLERK_VERCEL_KEYS=dev."
    if [ "$DRY_RUN" = 1 ]; then
      echo "[dry-run] would prompt for production Clerk keys and set them in Vercel Production"
    else
      local PROD_PK PROD_SK
      read -r -p "Production NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY (blank to skip): " PROD_PK
      if [ -n "$PROD_PK" ]; then
        read -r -s -p "Production CLERK_SECRET_KEY: " PROD_SK; echo
        case "$PROD_PK" in pk_live_*) ;; *) warn "That key is not pk_live_*; continuing anyway.";; esac
        vercel_env NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY "$PROD_PK" config
        vercel_env CLERK_SECRET_KEY "$PROD_SK" secret
      else
        warn "Skipped Clerk keys on Vercel: the production deploy will not authenticate until you set them."
      fi
    fi
  fi

  # Previews are disabled by policy: nothing is set for the Preview environment on purpose.
  if confirm "Deploy to PRODUCTION now (real data DB)?"; then
    vcli vercel deploy --prod --yes
  else
    echo "Skipped. Deploy later with: vercel deploy --prod"
  fi
}

# ---------- Run selected steps (always in dependency order) ----------
want turso  && step_turso
want clerk  && step_clerk
want vercel && step_vercel

say "Done."
