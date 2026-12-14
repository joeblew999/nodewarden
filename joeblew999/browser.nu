#!/usr/bin/env nu
# Run via mise tasks only: browser:dev, browser:remy-sport.
#
# Opens Chrome as the right profile. One profile per identity: your everyday
# one for every project's accounts, "Remy Sport" for the brand's own accounts
# (its cookies and logins kept apart). Personal browsing stays in Safari.
# Each run checks the profile and opens only what's still missing: the
# Bitwarden extension's page, and Chrome's password setting while Chrome
# still offers to save passwords itself (it would ask alongside Bitwarden).

const EXT = "nngceckbapebfimnlniiiahkandclblb"
const STORE = "https://chromewebstore.google.com/detail/bitwarden-password-manager/nngceckbapebfimnlniiiahkandclblb"

def chrome-dir [] { $env.HOME | path join "Library/Application Support/Google/Chrome" }

def url [] {
  let u = ($env.NODEWARDEN_URL? | default "")
  if $u == "" { print -e "  ✗ NodeWarden's address isn't set on this Mac: mise run setup"; exit 1 }
  $u
}

# The NodeWarden account email this Mac's command line is signed in with.
def account-email [] {
  let st = (with-env {BITWARDENCLI_APPDATA_DIR: ($env.NODEWARDEN_BW_DIR? | default "")} { do { ^bw status } | complete })
  try { $st.stdout | from json | get -o userEmail | default "the one you log in to the website with" } catch { "the one you log in to the website with" }
}

def read-json [p: string] { if ($p | path exists) { try { open --raw $p | from json } catch { {} } } else { {} } }

# The name Chrome shows for a profile (on the round button, top right).
def shown-name [dir: string, fallback: string] {
  read-json (chrome-dir | path join "Local State") | get -o profile.info_cache | default {} | get -o $dir | get -o name | default $fallback
}

def open-profile [dir: string, fallback: string, folders: string] {
  let u = (url)
  let has_ext = (chrome-dir | path join $dir "Extensions" $EXT | path exists)
  let chrome_saves = ((read-json (chrome-dir | path join $dir "Preferences")) | get -o credentials_enable_service) != false
  let tabs = ([] | append (if $has_ext { [] } else { [$STORE] }) | append (if $chrome_saves { ["chrome://password-manager/settings"] } else { [] }))
  ^open -na "Google Chrome" --args $"--profile-directory=($dir)" --no-first-run ...(if ($tabs | is-empty) { ["chrome://newtab"] } else { $tabs })
  let name = (shown-name $dir $fallback)
  print $"  ✓ Chrome opened as \"($name)\": that name is on the round button at the top right of the window."
  if $chrome_saves {
    print "  ! Chrome still offers to save passwords here. In the settings tab that opened, switch off"
    print "    \"Offer to save passwords\", so only Bitwarden asks."
  }
  if $has_ext {
    print $"  ✓ Bitwarden is installed here. Click its shield icon; if it asks you to log in, check the"
    print $"    server says ($u) \(else: Logging in on → Self-hosted → that address\)."
  } else {
    print "  Connect Bitwarden in this profile (the store tab that opened). You need no Bitwarden"
    print "  account: Bitwarden is only the app, and you log in to your own NodeWarden."
    print "    1. Add to Chrome (publisher: Bitwarden Inc.), confirm. Puzzle icon → pin Bitwarden."
    print "    2. Click the shield → Log in. Never \"Create account\" or a link to the web app"
    print "       (that's bitwarden.com, not your vault)."
    print "    3. Under the email box, small grey text: \"Accessing: bitwarden.com ⌄\" (scroll down in"
    print "       the panel if needed). Click bitwarden.com → self-hosted. In \"Self-host server URL\":"
    print $"         ($u)"
    print "       → Save. The line now says \"Accessing: self-hosted\"."
    print $"    4. Email: your NodeWarden one \((account-email)\) → Continue → master password."
    print "    5. \"Awaiting security key interaction…\" = your passkey, the second login step. The panel"
    print "       can't show the Touch ID prompt: click Read security key, then in the tab that opens"
    print "       click Read security key again and use Touch ID. Bitwarden then shows your vault."
  }
  print $"  When Bitwarden offers to save a login here, pick the folder: ($folders)."
}

def "main dev" [] {
  open-profile "Default" "Your Chrome" "Shared, or Projects/<repo> for one project's account"
}

def "main remy-sport" [] {
  let dir = (chrome-dir | path join "Remy Sport")
  if not ($dir | path exists) {
    mkdir $dir
    {profile: {name: "Remy Sport", password_manager_enabled: false}, credentials_enable_service: false, credentials_enable_autosignin: false} | to json | save ($dir | path join "Preferences")
    print "  ✓ Chrome profile \"Remy Sport\" created (Chrome's own password saving off)"
  }
  open-profile "Remy Sport" "Remy Sport" "Remy Sport/Social"
}

def main [] { print "usage: browser.nu dev|remy-sport (via mise run browser:dev / browser:remy-sport)" }
