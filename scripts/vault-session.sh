#!/bin/sh
# Run via mise tasks only: vault:setup, vault:unlock.
#
# The part of the vault tasks that needs you at the keyboard, in plain sh so
# the prompts read straight from your terminal:
#   - first time on this Mac: sign the command line in to NodeWarden with your
#     personal API key (the command line can't use passkeys, as login or 2FA);
#   - unlock NodeWarden with your master password;
#   - for setup: unlock the old bitwarden.com vault too, if its saved session
#     has expired (read only).
# Then it hands the unlocked sessions to scripts/vault.nu, which does the rest
# without asking anything. Never prints secrets.
set -eu

cmd="${1:?usage: vault-session.sh setup|unlock}"
here=$(cd "$(dirname "$0")" && pwd)
dst_dir="$NODEWARDEN_BW_DIR"
src_dir="${VAULT_SOURCE_DIR:-$HOME/Library/Application Support/Bitwarden CLI}"
config="${FNOX_CONFIG_DIR:-$HOME/.config/fnox}/config.toml"
mkdir -p "$dst_dir"

# bw status fields, without jq: status (unauthenticated|locked|unlocked), serverUrl
field() { sed -n "s/.*\"$1\":\"\\([^\"]*\\)\".*/\\1/p"; }
state() { env -u BW_SESSION BITWARDENCLI_APPDATA_DIR="$1" ${2:+BW_SESSION="$2"} bw status 2>/dev/null | field status; }
server() { env -u BW_SESSION BITWARDENCLI_APPDATA_DIR="$1" bw status 2>/dev/null | field serverUrl; }
saved_session() { FNOX_NON_INTERACTIVE=1 fnox get BW_SESSION </dev/null 2>/dev/null || true; }
same_url() { [ "${1%/}" = "${2%/}" ]; }
# Does NodeWarden answer at this address? (-k only for the self-test's local servers)
alive() {
  k=; [ "${NODE_TLS_REJECT_UNAUTHORIZED:-}" = 0 ] && k=-k
  curl -fsS -o /dev/null --max-time 15 $k "${1%/}/alive" 2>/dev/null
}
sign_out() {
  env -u BW_SESSION BITWARDENCLI_APPDATA_DIR="$dst_dir" bw logout >/dev/null 2>&1 || true
  if [ "$(state "$dst_dir")" != unauthenticated ]; then
    echo "  ✗ Could not sign this Mac's command line out of NodeWarden ($dst_dir)." >&2
    exit 1
  fi
  VAULT_TARGET_SESSION=""
}

if [ "$cmd" = unlock ] && ! grep -q '^\[providers\.shared\]' "$config" 2>/dev/null; then
  echo "  ✗ Projects still read from bitwarden.com. Run mise run vault:setup first (it unlocks NodeWarden as part of the move)." >&2
  exit 1
fi

# ── NodeWarden ───────────────────────────────────────────────────────────────
# Sign this Mac's command line in with the personal API key (it can't use passkeys).
api_key_signin() {
  env -u BW_SESSION BITWARDENCLI_APPDATA_DIR="$dst_dir" bw config server "$NODEWARDEN_URL" >/dev/null
  echo "  $1"
  echo "  The command line can't use passkeys, so it signs in with your API key:"
  echo "    open $NODEWARDEN_URL → Settings → API Key → View API Key (asks your master password),"
  echo "    then paste client_id and client_secret below."
  if ! env -u BW_CLIENTID -u BW_CLIENTSECRET -u BW_SESSION BITWARDENCLI_APPDATA_DIR="$dst_dir" bw login --apikey >/dev/null \
     || [ "$(state "$dst_dir")" = unauthenticated ]; then
    echo "  ✗ Sign-in with the API key failed (see the message above). Check client_id and client_secret, then run this again." >&2
    exit 1
  fi
  echo "  ✓ signed in"
}

# Sets dst to an unlocked session: the one given or kept in the keychain, else asks.
unlock_nodewarden() {
  dst="${VAULT_TARGET_SESSION:-}"
  [ -n "$dst" ] && [ "$(state "$dst_dir" "$dst")" = unlocked ] || dst="$(saved_session)"
  if [ -z "$dst" ] || [ "$(state "$dst_dir" "$dst")" != unlocked ]; then
    echo "  Unlock NodeWarden with your master password:"
    dst=$(env -u BW_SESSION BITWARDENCLI_APPDATA_DIR="$dst_dir" bw unlock --raw) || true
    if [ -z "$dst" ] || [ "$(state "$dst_dir" "$dst")" != unlocked ]; then
      echo "  ✗ NodeWarden is not unlocked (see the message above)." >&2
      exit 1
    fi
  fi
}

sync_nodewarden() {
  env -u BW_SESSION BITWARDENCLI_APPDATA_DIR="$dst_dir" BW_SESSION="$dst" BW_NOINTERACTION=true bw sync 2>&1
}

case "$(state "$dst_dir")" in
  unlocked|locked)
    # NODEWARDEN_URL (mise.local.toml) is where NodeWarden lives. When it moves
    # there, sign in there once; until it answers there, keep using the old one.
    was="$(server "$dst_dir")"
    if ! same_url "$was" "$NODEWARDEN_URL"; then
      if alive "$NODEWARDEN_URL"; then
        sign_out
        api_key_signin "NodeWarden moved from $was to $NODEWARDEN_URL, so this Mac's command line signs in there once."
      else
        echo "  ! NodeWarden doesn't answer at $NODEWARDEN_URL yet (mise run edge:setup, then mise run deploy): using $was until it does."
        NODEWARDEN_URL="$was"
      fi
    fi ;;
  *) api_key_signin "First sign-in of this Mac's command line to NodeWarden ($NODEWARDEN_URL)." ;;
esac
unlock_nodewarden

# Fetch the latest from NodeWarden (items added in the web vault or the browser
# appear only after a sync). NodeWarden ends a command-line sign-in that goes
# unused for 30 days, or when you sign out all devices: then sign in again.
if ! out=$(sync_nodewarden); then
  if [ "$(state "$dst_dir")" = unauthenticated ] || printf '%s' "$out" | grep -qiE 'invalid|expired|unauthori|401|refresh|logged|grant|security stamp'; then
    sign_out
    api_key_signin "NodeWarden no longer accepts this Mac's command-line sign-in (unused for 30 days, or all devices signed out)."
    unlock_nodewarden
    if ! out=$(sync_nodewarden); then
      echo "  ✗ NodeWarden still refuses this Mac: $(printf '%s' "$out" | tail -1)" >&2
      exit 1
    fi
  else
    echo "  ! Could not reach NodeWarden to fetch the latest ($(printf '%s' "$out" | tail -1)); using what this Mac already has."
  fi
fi
echo "  ✓ NodeWarden unlocked"

if [ "$cmd" = unlock ]; then
  VAULT_TARGET_SESSION="$dst" exec nu "$here/vault.nu" unlock
fi

# ── the old vault (bitwarden.com), setup only, read only ─────────────────────
src=""
s_state="$(state "$src_dir")"
if [ -n "$s_state" ] && [ "$s_state" != unauthenticated ] && ! same_url "$(server "$src_dir")" "$NODEWARDEN_URL"; then
  src="${VAULT_SOURCE_SESSION:-}"
  [ -n "$src" ] && [ "$(state "$src_dir" "$src")" = unlocked ] || src="$(saved_session)"
  if [ -z "$src" ] || [ "$(state "$src_dir" "$src")" != unlocked ]; then
    echo "  Unlock the old bitwarden.com vault with ITS master password (nothing there is changed):"
    src=$(env -u BW_SESSION BITWARDENCLI_APPDATA_DIR="$src_dir" bw unlock --raw) || true
    if [ -z "$src" ] || [ "$(state "$src_dir" "$src")" != unlocked ]; then
      echo "  ✗ bitwarden.com is not unlocked (see the message above)." >&2
      exit 1
    fi
  fi
  echo "  ✓ bitwarden.com unlocked (read only)"
fi

VAULT_TARGET_SESSION="$dst" VAULT_SOURCE_SESSION="$src" exec nu "$here/vault.nu" setup
