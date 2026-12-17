#!/bin/sh
# Run via mise only: mise run setup.
#
# Sets up this Mac for NodeWarden, the one password vault for every joeblew999
# project. Safe to re-run: each step checks first and only does what's missing.
# It does what a machine can do, asks only for what only you know (the address
# the first time, your API key the first time, your master password), and ends
# with the clicks that only you can make. Never prints secrets.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
root=$(dirname "$here")
local_env="$here/local.env"   # never committed (joeblew999/.gitignore)
step() { printf '\n── %s\n' "$1"; }
ask_yes() { printf '  %s [y/N] ' "$1"; read -r a; case "$a" in y|Y|yes) return 0 ;; *) return 1 ;; esac; }

step "1/6 Tools"
(cd "$root" && mise install --quiet && mise run --quiet install)
echo "  ✓ bw, fnox, nushell, node (mise.toml [tools]) and the npm packages are installed"

step "2/6 NodeWarden's address"
url="${NODEWARDEN_URL:-}" asked=
if [ -z "$url" ]; then
  printf '  NodeWarden address (https://…): '
  read -r url
  asked=1
fi
url="${url%/}"
case "$url" in https://?*) ;; *) echo "  ✗ The address must start with https://" >&2; exit 1 ;; esac
k=; [ "${NODE_TLS_REJECT_UNAUTHORIZED:-}" = 0 ] && k=-k   # the self-test's local servers only
if ! curl -fsS -o /dev/null --max-time 15 $k "$url/alive" 2>/dev/null; then
  echo "  ✗ NodeWarden doesn't answer at $url (check the address, or mise run edge:status)." >&2
  exit 1
fi
if [ -n "$asked" ] && ! grep -qs '^NODEWARDEN_URL=' "$local_env"; then
  printf '# This checkout only, never committed: where NodeWarden answers.\nNODEWARDEN_URL=%s\n' "$url" >> "$local_env"
  echo "  ✓ saved in joeblew999/local.env (never committed, so it stays off GitHub)"
fi
export NODEWARDEN_URL="$url"
echo "  ✓ NodeWarden answers at $url"

step "3/6 Command line and projects → NodeWarden"
sh "$here/vault-session.sh" unlock

nu "$here/vault.nu" install-global

step "4/6 Cloudflare (to deploy and manage NodeWarden from this Mac)"
if (cd "$root" && wrangler whoami 2>/dev/null) | grep -q 'You are logged in'; then
  echo "  ✓ wrangler is signed in to Cloudflare"
else
  echo "  Sign wrangler in to Cloudflare (a browser opens):"
  (cd "$root" && wrangler login)
fi

step "5/6 Every project can read its secrets"
if ! nu "$here/vault.nu" check; then
  echo "  ! Some secrets above are missing or unreadable; each line says why and what to run."
fi
if nu "$here/vault.nu" audit > /dev/null 2>&1; then
  echo "  ✓ every repo follows the secrets rule (mise run vault:audit)"
else
  echo "  ! Some repos don't follow the secrets rule yet; the list and fixes: mise run vault:audit"
fi

step "6/6 Bitwarden apps"
if [ -d /Applications/Bitwarden.app ]; then
  echo "  ✓ Bitwarden desktop app installed"
elif ask_yes "The Bitwarden desktop app isn't installed (optional: unlock with Touch ID, passkeys outside the browser). Install it?"; then
  if command -v brew >/dev/null 2>&1; then brew install --cask bitwarden; else open "https://bitwarden.com/download/"; fi
fi
# The extension, wherever it's installed: Chrome profiles and Firefox profiles.
found=
chrome="$HOME/Library/Application Support/Google/Chrome"
for d in "$chrome"/*/Extensions/nngceckbapebfimnlniiiahkandclblb; do
  [ -d "$d" ] && found="$found, Chrome ($(basename "$(dirname "$(dirname "$d")")"))"
done
for d in "$HOME/Library/Application Support/Firefox/Profiles"/*/extensions/'{446900e4-71c2-419f-a6a7-df9c091e268b}.xpi'; do
  [ -f "$d" ] && found="$found, Firefox"
done
if [ -n "$found" ]; then
  echo "  ✓ Bitwarden extension in: ${found#, }"
else
  echo "  – No browser on this Mac has the Bitwarden extension yet: see 3. below (mise run browser:dev)."
fi

cat <<EOF

✓ This Mac is set up. Left for you (they need your master password or Touch ID):
  1. Each Bitwarden app and browser extension, on every device (phone too):
     log out → on the login screen choose Self-hosted → Server URL:
       $url
     → Save → log in.
  2. Passkeys: open $url → Settings → add a passkey.
     Passkeys belong to an address, so add them again after any address change.
  3. Chrome, one profile per identity (each command opens Chrome as that profile
     and says what's left there):
       mise run browser:dev          every project's accounts ("Dev")
       mise run browser:remy-sport   the Remy Sport brand's own accounts
EOF
