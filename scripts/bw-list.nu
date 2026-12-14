#!/usr/bin/env nu
# Run via: mise run bw:list
# Lists login items in the vault with their password lengths, never the values.

let session = (try { ^fnox get BW_SESSION | str trim } catch { "" })
if ($session | is-empty) {
  print --stderr "✗ no BW_SESSION in the keychain: mise run bw:unlock"
  exit 1
}
$env.BW_SESSION = $session

let status = (^bw status | from json)
if ($status.status != "unlocked") {
  print --stderr $"✗ vault is ($status.status): mise run bw:unlock"
  exit 1
}

^bw list items
| from json
| where type == 1
| each {|it| { name: $it.name, bytes: ($it.login.password? | default "" | str length) } }
| sort-by name
| each {|r| $"  ($r.name)\t($r.bytes) bytes" }
| str join "\n"
| print
