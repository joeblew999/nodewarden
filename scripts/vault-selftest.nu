#!/usr/bin/env nu
# Run via: mise run vault:selftest
# Rehearses vault:setup end to end against two throwaway local NodeWarden
# servers (mise run selftest:server 47871 / 47872), with fake secrets, a test
# fnox config dir and a test keychain service. Nothing real is read or changed.
# Each server needs one account: selftest@example.com with the password below.

const PW = "selftest-only-not-a-real-password-42"
const EMAIL = "selftest@example.com"
const SRC_URL = "https://127.0.0.1:47871"
const DST_URL = "https://127.0.0.1:47872"
const KC = "fnox-vault-selftest"

def login [dir: string, url: string] {
  with-env {BITWARDENCLI_APPDATA_DIR: $dir, SELFTEST_PW: $PW, NODE_TLS_REJECT_UNAUTHORIZED: "0"} {
    ^bw config server $url | ignore
    ^bw login $EMAIL --passwordenv SELFTEST_PW --raw | str trim
  }
}

def --wrapped bwj [dir: string, session: string, ...args: string] {
  let input = $in
  with-env {BITWARDENCLI_APPDATA_DIR: $dir, BW_SESSION: $session, BW_NOINTERACTION: "true", NODE_TLS_REJECT_UNAUTHORIZED: "0"} {
    if $input == null { ^bw ...$args | from json } else { $input | ^bw ...$args | from json }
  }
}

def mk [dir: string, s: string, kind: string, obj: record] { $obj | to json -r | encode base64 | bwj $dir $s create $kind }

def item [name: string, value: string, folder: any] {
  {type: 1, name: $name, notes: null, favorite: false, reprompt: 0, fields: [], folderId: $folder,
   login: {username: null, password: $value, totp: null, uris: []}}
}

# Empties a test account, so every run starts from the same state.
def wipe [dir: string, s: string] {
  with-env {BITWARDENCLI_APPDATA_DIR: $dir, BW_SESSION: $s, BW_NOINTERACTION: "true", NODE_TLS_REJECT_UNAUTHORIZED: "0"} {
    ^bw sync | ignore
    for i in (^bw list items | from json) { ^bw delete item $i.id --permanent | ignore }
    for f in (^bw list folders | from json | where id != null) { ^bw delete folder $f.id | ignore }
  }
}

def main [] {
  let vault = ($env.FILE_PWD | path join "vault.nu")
  let base = (mktemp -d)
  let src_dir = ($base | path join "bw-src")
  let dst_dir = ($base | path join "bw-dst")
  let cfg = ($base | path join "fnox")
  let root = ($base | path join "projects")
  for d in [$src_dir $dst_dir $cfg ($root | path join "proj-a") ($root | path join "remy-test") ($root | path join "proj-b")] { mkdir $d }

  # ── fixture: an old-style fnox setup reading from fnox-secrets
  $"[providers.keychain]\ntype = \"keychain\"\nservice = \"($KC)\"\n\n[secrets]\nBW_SESSION = { provider = \"keychain\", value = \"BW_SESSION\" }\n\n[providers.bitwarden]\ntype = \"bitwarden\"\nfolder = \"fnox-secrets\"   # old\n\n[daemon]\nenabled = false\n" | save ($cfg | path join "config.toml")
  "# proj-a test\n[providers.bitwarden]\ntype = \"bitwarden\"\nfolder = \"fnox-secrets\"\n\n[secrets]\nA_ONLY = { provider = \"bitwarden\", value = \"A_ONLY\" }\nSHARED_X = { provider = \"bitwarden\", value = \"SHARED_X\" }\nKC_ONLY = { provider = \"keychain\", value = \"KC_ONLY\" }\n" | save ($root | path join "proj-a/fnox.toml")
  "[secrets]\nSHARED_X = { provider = \"bitwarden\", value = \"SHARED_X\" }\nREMY_KEY = { provider = \"bitwarden\", value = \"REMY_SECRET\" }\n\n# the profile's own comment\n[profiles.prof.secrets]\nP_SECRET = { provider = \"bitwarden\", value = \"P_SECRET\" }\n" | save ($root | path join "remy-test/fnox.toml")
  "[secrets]\nSHARED_X = { provider = \"bitwarden\", value = \"SHARED_X\" }\nB_BAD = { keychain = \"MISSING_ONE\" }\n" | save ($root | path join "proj-b/fnox.toml")

  let env_test = {FNOX_CONFIG_DIR: $cfg, FNOX_DAEMON: "off", VAULT_PROJECTS_ROOT: $root, VAULT_SOURCE_DIR: $src_dir,
                  NODEWARDEN_BW_DIR: $dst_dir, BITWARDENCLI_APPDATA_DIR: $dst_dir, NODEWARDEN_URL: $DST_URL,
                  NODE_TLS_REJECT_UNAUTHORIZED: "0", NODE_NO_WARNINGS: "1", BW_NOINTERACTION: "true"}

  # keychain-only secret (test service)
  with-env $env_test { do { cd $base; "kc-value" | ^fnox set --global -p keychain KC_ONLY } | complete | ignore }

  # ── seed the "old vault" (server 8787)
  print "seeding the stand-in old vault…"
  let ss = (login $src_dir $SRC_URL)
  wipe $src_dir $ss
  let old = (mk $src_dir $ss folder {name: "fnox-secrets"}).id
  let web = (mk $src_dir $ss folder {name: "Websites"}).id
  for kv in [[A_ONLY a-only-value] [SHARED_X shared-x-value] [REMY_SECRET remy-value] [P_SECRET profile-value] [OLD_UNUSED old-value] [BW_SESSION stale-session]] {
    mk $src_dir $ss item (item $kv.0 $kv.1 $old) | ignore
  }
  mk $src_dir $ss item {type: 1, name: "example.com", notes: "web notes", favorite: true, reprompt: 0, folderId: $web,
    fields: [{name: "pin", value: "1234", type: 1}],
    login: {username: "u@example.com", password: "pw-web", totp: "JBSWY3DPEHPK3PXP", uris: [{match: null, uri: "https://example.com/login"}]}} | ignore
  mk $src_dir $ss item {type: 2, name: "Loose note", notes: "note body", favorite: false, reprompt: 0, folderId: null, fields: [], secureNote: {type: 0}} | ignore
  let ds = (login $dst_dir $DST_URL)
  wipe $dst_dir $ds

  # ── run the real setup against the test world
  print "running vault setup against the test world…"
  let run = (with-env ($env_test | merge {VAULT_SOURCE_SESSION: $ss, VAULT_TARGET_SESSION: $ds}) { do { cd $base; ^nu $vault setup } | complete })
  print ($run.stdout | lines | each {|l| $"  │ ($l)" } | str join "\n")
  if ($run.stderr | str trim | is-not-empty) { print ($run.stderr | lines | each {|l| $"  │ ! ($l)" } | str join "\n") }

  # ── assertions (values compared here, never printed)
  mut fails = []
  let folders = (bwj $dst_dir $ds list folders | where id != null)
  let items = (bwj $dst_dir $ds list items | each {|i| $i | upsert folderId ($i.folderId? | default null) })
  def fid [folders: list, n: string] { $folders | where name == $n | get -o 0.id }
  let expect = [
    [name folder password];
    [A_ONLY "Projects/proj-a" a-only-value] [KC_ONLY "Projects/proj-a" kc-value] [SHARED_X Shared shared-x-value]
    [REMY_SECRET "Remy Sport/Dev" remy-value] [P_SECRET "Remy Sport/Dev" profile-value] [OLD_UNUSED Unused old-value]
  ]
  for e in $expect {
    let hit = ($items | where name == $e.name and folderId == (fid $folders $e.folder))
    if ($hit | length) != 1 or ($hit.0.login.password != $e.password) { $fails = ($fails | append $"($e.name) not in ($e.folder) with its value") }
  }
  for f in ["Remy Sport" "Remy Sport/Social" "Projects/proj-b" "Websites"] { if (fid $folders $f) == null { $fails = ($fails | append $"folder ($f) missing") } }
  if ($items | where name == "BW_SESSION" | is-not-empty) { $fails = ($fails | append "BW_SESSION was copied") }
  let w = ($items | where name == "example.com")
  if ($w | length) != 1 or $w.0.folderId != (fid $folders "Websites") or $w.0.login.username != "u@example.com" or $w.0.login.password != "pw-web" or $w.0.login.totp != "JBSWY3DPEHPK3PXP" or $w.0.login.uris.0.uri != "https://example.com/login" or $w.0.notes != "web notes" or $w.0.fields.0.value != "1234" or $w.0.favorite != true {
    $fails = ($fails | append "website login not copied faithfully")
  }
  let n = ($items | where name == "Loose note")
  if ($n | length) != 1 or $n.0.folderId != null or $n.0.notes != "note body" or $n.0.type != 2 { $fails = ($fails | append "secure note not copied faithfully") }

  def reads [env_test: record, dir: string, key: string, profile: string] {
    with-env $env_test { do { cd $dir; if $profile == "" { ^fnox get $key } else { ^fnox -P $profile get $key } } | complete }
  }
  let t = ($env_test | merge {VAULT_TARGET_SESSION: $ds})
  for r in [[proj-a A_ONLY "" a-only-value] [proj-a KC_ONLY "" kc-value] [proj-a SHARED_X "" shared-x-value] [remy-test REMY_KEY "" remy-value] [remy-test P_SECRET prof profile-value]] {
    let got = (reads $t ($root | path join $r.0) $r.1 $r.2)
    if $got.exit_code != 0 or ($got.stdout | str trim) != $r.3 { $fails = ($fails | append $"fnox in ($r.0) cannot read ($r.1) from NodeWarden") }
  }
  if (reads $t ($root | path join "proj-b") B_BAD "").exit_code == 0 { $fails = ($fails | append "B_BAD should be missing before vault:set") }
  if not ($run.stdout =~ 'vault:set MISSING_ONE') { $fails = ($fails | append "setup did not report MISSING_ONE as missing") }

  # vault:set fills the missing one; then everything reads
  with-env ($t | merge {VAULT_VALUE: "missing-value"}) { do { cd $base; ^nu $vault set MISSING_ONE } | complete | ignore }
  let got = (reads $t ($root | path join "proj-b") B_BAD "")
  if $got.exit_code != 0 or ($got.stdout | str trim) != "missing-value" { $fails = ($fails | append "vault:set MISSING_ONE did not make proj-b readable") }

  # re-running is safe: nothing copied twice, nothing left to switch
  let again = (with-env $t { do { cd $base; ^nu $vault setup } | complete })
  if not ($again.stdout =~ 'copied: 0') { $fails = ($fails | append "second setup run copied something again") }
  if ($again.exit_code != 0) { $fails = ($fails | append "second setup run failed") }
  let dup = (bwj $dst_dir $ds list items | each {|i| $i | upsert folderId ($i.folderId? | default null) } | group-by name | transpose k v | where {|g| ($g.v | length) > 1 })
  if ($dup | is-not-empty) { $fails = ($fails | append $"duplicates after re-run: ($dup.k | str join ', ')") }

  print "  │ rewritten remy-test/fnox.toml:"
  print (open --raw ($root | path join "remy-test/fnox.toml") | lines | each {|l| $"  │   ($l)" } | str join "\n")

  # ── clean up the test world
  for d in [$src_dir $dst_dir] { with-env {BITWARDENCLI_APPDATA_DIR: $d, NODE_TLS_REJECT_UNAUTHORIZED: "0"} { ^bw logout | complete | ignore } }
  for a in [BW_SESSION KC_ONLY] { do -i { ^security delete-generic-password -s $KC -a $a } | complete | ignore }
  rm -rf $base

  print ""
  if ($fails | is-empty) { print "✓ self-test passed: copy, folders, website login, note, keychain secret, switch-over, profiles, vault:set and re-run all work" } else {
    for f in $fails { print $"✗ ($f)" }
    exit 1
  }
}
