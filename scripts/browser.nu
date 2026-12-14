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
    print "  Connect Bitwarden in this profile (the store tab that opened):"
    print "    1. Add to Chrome (publisher: Bitwarden Inc.), confirm, then pin it: puzzle icon → pin Bitwarden."
    print $"    2. Click the shield. At \"Logging in on\" choose Self-hosted, Server URL: ($u), Save."
    print "    3. Log in: your email, then your passkey or master password."
    print "    4. In Bitwarden: Settings → Notifications → turn on \"Ask to add login\"."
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
