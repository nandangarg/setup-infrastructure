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
# Policy:
#   - Turso creds and Clerk development keys both go to .env.local (gitignored). NOTE: `next dev`
#     reads .env.local, so local dev will use the Turso DB created here, not local-dev.db.
#     Turso creds are pushed to Vercel's *Production* environment only.
#   - Vercel gets Clerk *production* keys that you paste in (never the dev keys).
# Secrets are never echoed and never passed as command-line arguments.
#
# NOTE: Clerk CLI flags for `apps create` / `link` / `env pull` are not fully documented,
# so those steps run interactively; check `clerk <cmd> --help` if a step behaves differently.
# See README.md for full documentation.

set -euo pipefail

DRY_RUN="${DRY_RUN:-0}"
LOCAL_ENV_FILE="${LOCAL_ENV_FILE:-.env.local}"
TURSO_ENV_FILE="${TURSO_ENV_FILE:-.env.local}"

say()  { printf '\n==> %s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
run()  { if [ "$DRY_RUN" = 1 ]; then printf '[dry-run] %s\n' "$*"; else "$@"; fi; }
confirm() { # confirm "question"  -> returns 0 on yes
  local a; read -r -p "$1 [y/N] " a; [[ "$a" =~ ^[Yy]$ ]]
}

usage() { sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//'; }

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
    else ( set -a; . "./$TURSO_ENV_FILE"; set +a; npm run db:migrate ); fi
  fi
}

# ---------- 3. Clerk ----------
step_clerk() {
  say "Clerk (interactive; follow the CLI prompts)"
  run clerk auth login
  echo "Creating the Clerk application. Use the name: $NAME"
  run clerk apps create
  run clerk link
  run clerk env pull        # writes development keys into the project's env file
  if [ "$DRY_RUN" != 1 ]; then
    if [ -z "$(get_env NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY)" ] || [ -z "$(get_env CLERK_SECRET_KEY)" ]; then
      warn "'clerk env pull' did not leave both Clerk keys in $LOCAL_ENV_FILE or .env.local."
      warn "Paste them from the Clerk dashboard (input hidden)."
      local pk sk
      read -r -p "NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY: " pk
      read -r -s -p "CLERK_SECRET_KEY: " sk; echo
      set_env "$LOCAL_ENV_FILE" NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY "$pk"
      set_env "$LOCAL_ENV_FILE" CLERK_SECRET_KEY "$sk"
    fi
  fi
  echo "Local Clerk dev keys are in place."
}

# ---------- 4. Vercel ----------
vercel_env() { # vercel_env KEY VALUE [secret|config]  -> Production only, value via stdin
  # secret = stored as Sensitive (value unreadable after saving); config = readable.
  local key="$1" value="$2" kind="${3:-config}" flag="--no-sensitive"
  [ "$kind" = secret ] && flag="--sensitive"
  if [ "$DRY_RUN" = 1 ]; then printf '[dry-run] vercel env add %s production %s\n' "$key" "$flag"; return; fi
  vercel env rm "$key" production --yes >/dev/null 2>&1 || true
  printf '%s' "$value" | vercel env add "$key" production "$flag" >/dev/null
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
  run vercel link --yes --project "$NAME"
  run vercel git connect            # connects this repo's 'origin' to the Vercel project

  vercel_env TURSO_DATABASE_URL "$TURSO_URL"   config
  vercel_env TURSO_AUTH_TOKEN   "$TURSO_TOKEN" secret

  echo
  echo "Clerk keys for Vercel Production must come from a PRODUCTION Clerk instance"
  echo "(run 'clerk deploy' for your domain/DNS, then 'clerk env pull --print')."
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

  # Previews are disabled by policy: nothing is set for the Preview environment on purpose.
  if confirm "Deploy to PRODUCTION now (real data DB)?"; then
    run vercel deploy --prod
  else
    echo "Skipped. Deploy later with: vercel deploy --prod"
  fi
}

# ---------- Run selected steps (always in dependency order) ----------
want turso  && step_turso
want clerk  && step_clerk
want vercel && step_vercel

say "Done."
