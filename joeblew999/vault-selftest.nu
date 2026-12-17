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

# The test account's personal API key, fetched the way the web vault does it
# (sign in with the master password hash, then ask for the key).
# Signs the test account in over the API: {hash, token} (master password hash, access token).
def test-auth [url: string] {
  let pre = (http post --insecure --content-type application/json $"($url)/identity/accounts/prelogin" {email: $EMAIL})
  let iters = ($pre | get -o kdfIterations | default ($pre | get -o KdfIterations) | into string)
  let hash = (^python3 -I -c "import hashlib,base64,sys; pw,em,it=sys.argv[1],sys.argv[2],int(sys.argv[3]); mk=hashlib.pbkdf2_hmac('sha256',pw.encode(),em.lower().encode(),it,32); print(base64.b64encode(hashlib.pbkdf2_hmac('sha256',mk,pw.encode(),1,32)).decode())" $PW $EMAIL $iters | str trim)
  let tok = (http post --insecure --content-type application/x-www-form-urlencoded $"($url)/identity/connect/token" {
    grant_type: "password", username: $EMAIL, password: $hash, scope: "api offline_access",
    client_id: "cli", deviceType: "8", deviceIdentifier: (random uuid), deviceName: "selftest"})
  {hash: $hash, token: $tok.access_token}
}

# "Sign out all devices": every refresh and access token of the test account stops working.
def revoke-all [url: string] {
  let a = (test-auth $url)
  http delete --insecure --content-type application/json -H [Authorization $"Bearer ($a.token)"] --data {masterPasswordHash: $a.hash} $"($url)/api/devices" | ignore
}

def test-api-key [url: string] {
  let pre = (http post --insecure --content-type application/json $"($url)/identity/accounts/prelogin" {email: $EMAIL})
  let iters = ($pre | get -o kdfIterations | default ($pre | get -o KdfIterations) | into string)
  let hash = (^python3 -I -c "import hashlib,base64,sys; pw,em,it=sys.argv[1],sys.argv[2],int(sys.argv[3]); mk=hashlib.pbkdf2_hmac('sha256',pw.encode(),em.lower().encode(),it,32); print(base64.b64encode(hashlib.pbkdf2_hmac('sha256',mk,pw.encode(),1,32)).decode())" $PW $EMAIL $iters | str trim)
  let tok = (http post --insecure --content-type application/x-www-form-urlencoded $"($url)/identity/connect/token" {
    grant_type: "password", username: $EMAIL, password: $hash, scope: "api offline_access",
    client_id: "cli", deviceType: "8", deviceIdentifier: (random uuid), deviceName: "selftest"})
  let key = (http post --insecure --content-type application/json -H [Authorization $"Bearer ($tok.access_token)"] $"($url)/api/accounts/api-key" {masterPasswordHash: $hash})
  let uid = ($tok.access_token | split row "." | get 1 | decode base64 --url --nopad | decode | from json | get sub)
  {client_id: $"user.($uid)", client_secret: ($key | get -o apiKey | default ($key | get -o ApiKey))}
}

# Runs `nu vault.nu <cmd>` at a real terminal prompt and types the answers, the
# way a person does (prompts must be visible for this to work).
def at-prompt [env_run: record, base: string, vault: string, cmd: string, answers: list, --script: string = "vault-session.sh"] {
  let exp = ($base | path join "drive.exp")
  let lines = ($answers | enumerate | each {|a| $"expect -ex \"($a.item.0)\" { sleep 0.5; send \"$env\(SELFTEST_A($a.index)\)\\r\" } timeout { puts \"\\nTIMEOUT waiting for ($a.item.0)\"; exit 9 }" })
  (["set timeout 60" $"log_file -noappend ($env.FILE_PWD | path dirname | path join '.wrangler/selftest/prompt-transcript.log')" $"spawn sh ($vault | path dirname | path join $script) ($cmd)"] | append $lines | append ["expect eof" "catch wait result" "exit [lindex $result 3]"]) | str join "\n" | save -f $exp
  let typed = ($answers | enumerate | reduce -f {} {|a, acc| $acc | insert $"SELFTEST_A($a.index)" $a.item.1 })
  with-env ($env_run | merge $typed) { do { cd $base; ^expect $exp } | complete }
}

# Runs a command line in a real terminal, as you would type it. Fails (exit 7)
# if anything stops to ask y/n, since nobody would be there to answer.
def in-terminal [env_run: record, base: string, cmdline: string] {
  let exp = ($base | path join "term.exp")
  ["set timeout 60" $"log_file -noappend ($env.FILE_PWD | path dirname | path join '.wrangler/selftest/terminal-transcript.log')" $"spawn sh -c {($cmdline)}" "expect -ex \"(y/n)\" { puts \"\nASKED y/n\"; exit 7 } timeout { puts \"\nTIMEOUT\"; exit 9 } eof" "catch wait result" "exit [lindex $result 3]"] | str join "\n" | save -f $exp
  with-env $env_run { do { cd $base; ^expect $exp } | complete }
}

# This Mac's real NodeWarden state (keychain session entry, command-line data),
# as timestamps only: the self-test must leave both exactly as they were.
def real-state [] {
  let kc = (do { ^security find-generic-password -s fnox -a BW_SESSION } | complete | get stdout
    | parse --regex '"mdat"<timedate>=(?<t>\S+)' | get -o 0.t)
  let data = ($env.HOME | path join "Library/Application Support/Bitwarden CLI NodeWarden/data.json")
  {keychain: $kc, bw: (if ($data | path exists) { ls -l $data | get 0.modified } else { null })}
}

def main [] {
  let real_before = (real-state)
  let vault = ($env.FILE_PWD | path join "vault.nu")
  let base = (mktemp -d)
  let src_dir = ($base | path join "bw-src")
  let dst_dir = ($base | path join "bw-dst")
  let cfg = ($base | path join "fnox")
  let root = ($base | path join "projects")
  for d in [$src_dir $dst_dir $cfg ($root | path join "proj-a") ($root | path join "remy-test") ($root | path join "proj-b")] { mkdir $d }

  # ── fixture: an old-style fnox setup reading from fnox-secrets
  $"[providers.keychain]\ntype = \"keychain\"\nservice = \"($KC)\"\n\n[secrets]\nBW_SESSION = { provider = \"keychain\", value = \"BW_SESSION\" }\n\n[providers.bitwarden]\ntype = \"bitwarden\"\nfolder = \"fnox-secrets\"   # old\n\n[daemon]\nenabled = false\n" | save ($cfg | path join "config.toml")
  "# proj-a test\n[providers.bitwarden]\ntype = \"bitwarden\"\nfolder = \"fnox-secrets\"\n\n[secrets]\nA_ONLY = { provider = \"bitwarden\", value = \"A_ONLY\" }\nSHARED_X = { provider = \"bitwarden\", value = \"SHARED_X\" }\nKC_ONLY = { provider = \"keychain\", value = \"KC_ONLY\" }\nKC_PTR = { provider = \"bitwarden\", value = \"KC_PTR\" }\nRENAMED = { provider = \"bitwarden\", value = \"NEW_NAME\" }\nPART = { provider = \"bitwarden\", value = \"PART\" }\nPART_FAKE = { provider = \"bitwarden\", value = \"PART_FAKE\" }\n" | save ($root | path join "proj-a/fnox.toml")
  "[secrets]\nSHARED_X = { provider = \"bitwarden\", value = \"SHARED_X\" }\nREMY_KEY = { provider = \"bitwarden\", value = \"REMY_SECRET\" }\n\n# the profile's own comment\n[profiles.prof.secrets]\nP_SECRET = { provider = \"bitwarden\", value = \"P_SECRET\" }\n" | save ($root | path join "remy-test/fnox.toml")
  "[secrets]\nSHARED_X = { provider = \"bitwarden\", value = \"SHARED_X\" }\nB_BAD = { keychain = \"MISSING_ONE\" }\n" | save ($root | path join "proj-b/fnox.toml")

  # VAULT_EXTRA_REPOS emptied: local.env's would point the rehearsal at real checkouts.
  let env_test = {FNOX_CONFIG_DIR: $cfg, FNOX_DAEMON: "off", VAULT_PROJECTS_ROOT: $root, VAULT_EXTRA_REPOS: "", VAULT_SOURCE_DIR: $src_dir,
                  NODEWARDEN_BW_DIR: $dst_dir, BITWARDENCLI_APPDATA_DIR: $dst_dir, NODEWARDEN_URL: $DST_URL,
                  NODE_TLS_REJECT_UNAUTHORIZED: "0", NODE_NO_WARNINGS: "1", BW_NOINTERACTION: "true"}

  # keychain-only secret (test service)
  with-env $env_test { do { cd $base; "kc-value" | ^fnox set --global -p keychain KC_ONLY } | complete | ignore }   # vault:allow-keychain (the test's own keychain service)
  # the value behind an empty "pointer" item (account name differs from the item name)
  with-env $env_test { do { cd $base; "kc-ptr-value" | ^fnox set --global -p keychain KC_PTR_ACCT } | complete | ignore }   # vault:allow-keychain (the test's own keychain service)

  # ── seed the "old vault" (server 8787)
  print "seeding the stand-in old vault…"
  let ss = (login $src_dir $SRC_URL)
  wipe $src_dir $ss
  let old = (mk $src_dir $ss folder {name: "fnox-secrets"}).id
  let web = (mk $src_dir $ss folder {name: "Websites"}).id
  for kv in [[A_ONLY a-only-value] [SHARED_X shared-x-value] [REMY_SECRET remy-value] [P_SECRET profile-value] [OLD_UNUSED old-value] [OLD_NAME renamed-value] [PART_FAKE fake-value] [BW_SESSION stale-session]] {
    mk $src_dir $ss item (item $kv.0 $kv.1 $old) | ignore
  }
  mk $src_dir $ss item {type: 1, name: "example.com", notes: "web notes", favorite: true, reprompt: 0, folderId: $web,
    fields: [{name: "pin", value: "1234", type: 1}],
    login: {username: "u@example.com", password: "pw-web", totp: "JBSWY3DPEHPK3PXP", uris: [{match: null, uri: "https://example.com/login"}]}} | ignore
  # an older tool's placeholder: empty password, fields pointing at the keychain
  mk $src_dir $ss item {type: 1, name: "KC_PTR", notes: "kept in the keychain", favorite: false, reprompt: 0, folderId: $old,
    fields: [{name: "fnox_service", value: $KC, type: 0} {name: "fnox_account", value: "KC_PTR_ACCT", type: 0}],
    login: {username: "KC_PTR", password: null, totp: null, uris: []}} | ignore
  mk $src_dir $ss item {type: 2, name: "Loose note", notes: "note body", favorite: false, reprompt: 0, folderId: null, fields: [], secureNote: {type: 0}} | ignore
  let ds0 = (login $dst_dir $DST_URL)
  wipe $dst_dir $ds0
  let key = (test-api-key $DST_URL)
  # the target CLI starts signed out, so setup has to sign in at the prompts
  with-env {BITWARDENCLI_APPDATA_DIR: $dst_dir, NODE_TLS_REJECT_UNAUTHORIZED: "0"} { ^bw logout | complete | ignore }

  # ── run the real setup against the test world
  print "running vault setup against the test world…"
  let run = (at-prompt ($env_test | reject BW_NOINTERACTION | merge {VAULT_SOURCE_SESSION: $ss}) $base $vault "setup" [
    ["client_id:" $key.client_id] ["client_secret:" $key.client_secret] ["Master password:" $PW]])
  let ds = (with-env $env_test { do { cd $base; ^fnox get BW_SESSION } | complete | get stdout | str trim })
  print ($run.stdout | lines | each {|l| $"  │ ($l)" } | str join "\n")
  if ($run.stderr | str trim | is-not-empty) { print ($run.stderr | lines | each {|l| $"  │ ! ($l)" } | str join "\n") }

  # ── assertions (values compared here, never printed)
  mut fails = []
  let folders = (bwj $dst_dir $ds list folders | where id != null)
  let items = (bwj $dst_dir $ds list items | each {|i| $i | upsert folderId ($i.folderId? | default null) })
  def fid [folders: list, n: string] { $folders | where name == $n | get -o 0.id }
  let expect = [
    [name folder password];
    [A_ONLY "Projects/proj-a" a-only-value] [KC_ONLY "Projects/proj-a" kc-value] [KC_PTR "Projects/proj-a" kc-ptr-value] [SHARED_X Shared shared-x-value]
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
  for r in [[proj-a A_ONLY "" a-only-value] [proj-a KC_ONLY "" kc-value] [proj-a KC_PTR "" kc-ptr-value] [proj-a SHARED_X "" shared-x-value] [remy-test REMY_KEY "" remy-value] [remy-test P_SECRET prof profile-value]] {
    let got = (reads $t ($root | path join $r.0) $r.1 $r.2)
    if $got.exit_code != 0 or ($got.stdout | str trim) != $r.3 { $fails = ($fails | append $"fnox in ($r.0) cannot read ($r.1) from NodeWarden") }
  }
  # the same read in a terminal, as daily use: answers at once, asks nothing
  let term = (in-terminal ($t | reject -o FNOX_NON_INTERACTIVE BW_NOINTERACTION) $base $"cd '($root | path join proj-a)' && fnox get A_ONLY")
  if $term.exit_code != 0 or not ($term.stdout | str contains "a-only-value") { $fails = ($fails | append $"in a terminal, fnox get A_ONLY did not answer by itself \(exit ($term.exit_code)\)") }
  if (reads $t ($root | path join "proj-b") B_BAD "").exit_code == 0 { $fails = ($fails | append "B_BAD should be missing before vault:set") }
  if not ($run.stdout =~ 'vault:set MISSING_ONE') { $fails = ($fails | append "setup did not report MISSING_ONE as missing") }

  # vault:set fills the missing one; then everything reads
  with-env ($t | merge {VAULT_VALUE: "missing-value"}) { do { cd $base; ^nu $vault set MISSING_ONE } | complete | ignore }
  let got = (reads $t ($root | path join "proj-b") B_BAD "")
  if $got.exit_code != 0 or ($got.stdout | str trim) != "missing-value" { $fails = ($fails | append "vault:set MISSING_ONE did not make proj-b readable") }

  # fnox would read PART_FAKE for PART (it matches part of a name): check must say so
  let ck = (with-env $t { do { cd $base; ^nu $vault check proj-a } | complete })
  if $ck.exit_code == 0 or not ($ck.stdout =~ 'reads PART_FAKE instead') { $fails = ($fails | append "vault:check did not flag PART being read from PART_FAKE") }
  with-env ($t | merge {VAULT_VALUE: "part-value"}) { do { cd $base; ^nu $vault set PART } | complete | ignore }

  # a secret saved under an older name: vault:rename puts it where proj-a looks
  if (reads $t ($root | path join "proj-a") RENAMED "").exit_code == 0 { $fails = ($fails | append "RENAMED should be unreadable before vault:rename") }
  let rn = (with-env $t { do { cd $base; ^nu $vault rename OLD_NAME NEW_NAME } | complete })
  let got = (reads $t ($root | path join "proj-a") RENAMED "")
  if $rn.exit_code != 0 or $got.exit_code != 0 or ($got.stdout | str trim) != "renamed-value" { $fails = ($fails | append "vault:rename OLD_NAME NEW_NAME did not make proj-a's RENAMED readable") }
  let ck = (with-env $t { do { cd $base; ^nu $vault check proj-a } | complete })
  if $ck.exit_code != 0 { $fails = ($fails | append $"vault:check proj-a still fails after vault:set PART and vault:rename: ($ck.stdout | str trim)") }

  # daily use: lock, unlock at the prompt (master password only), read again
  with-env $t { do { cd $base; ^nu $vault lock } | complete | ignore }
  if (reads $t ($root | path join "proj-a") A_ONLY "").exit_code == 0 and ((with-env $t { do { cd $base; ^nu $vault status } | complete }).stdout =~ 'unlocked') { $fails = ($fails | append "vault:lock left NodeWarden unlocked") }
  let un = (at-prompt ($env_test | reject BW_NOINTERACTION) $base $vault "unlock" [["Master password:" $PW]])
  if not ($un.stdout =~ 'NodeWarden unlocked') { $fails = ($fails | append "vault:unlock at the prompt failed") }
  let ds = (with-env $env_test { do { cd $base; ^fnox get BW_SESSION } | complete | get stdout | str trim })
  let t = ($env_test | merge {VAULT_TARGET_SESSION: $ds})
  let got = (reads $t ($root | path join "proj-a") A_ONLY "")
  if $got.exit_code != 0 or ($got.stdout | str trim) != "a-only-value" { $fails = ($fails | append "after lock + unlock, proj-a cannot read A_ONLY") }

  # NodeWarden refuses the sign-in (all devices signed out, or 30 days unused):
  # vault:unlock signs in again with the API key by itself
  revoke-all $DST_URL
  let re = (at-prompt ($env_test | reject BW_NOINTERACTION) $base $vault "unlock" [
    ["client_id:" $key.client_id] ["client_secret:" $key.client_secret] ["Master password:" $PW]])
  if not ($re.stdout =~ 'no longer accepts') or not ($re.stdout =~ 'NodeWarden unlocked') { $fails = ($fails | append "vault:unlock did not sign in again after NodeWarden refused the old sign-in") }
  let ds = (with-env $env_test { do { cd $base; ^fnox get BW_SESSION } | complete | get stdout | str trim })
  let t = ($env_test | merge {VAULT_TARGET_SESSION: $ds})
  let got = (reads $t ($root | path join "proj-a") A_ONLY "")
  if $got.exit_code != 0 or ($got.stdout | str trim) != "a-only-value" { $fails = ($fails | append "after signing in again, proj-a cannot read A_ONLY") }

  # NodeWarden moves to a new address (NODEWARDEN_URL in joeblew999/local.env changes).
  # Not answering there yet: keep using the old address, asking nothing.
  let early = (at-prompt ($env_test | reject BW_NOINTERACTION | merge {NODEWARDEN_URL: "https://127.0.0.1:47999"}) $base $vault "unlock" [])
  if not ($early.stdout =~ "doesn't answer at") or not ($early.stdout =~ 'NodeWarden unlocked') { $fails = ($fails | append "vault:unlock did not keep using the old address while the new one doesn't answer yet") }
  # Answering there (the same test server under another name, as after
  # mise run deploy): sign in there once with the API key, then reads work.
  for move in [[($DST_URL | str replace "127.0.0.1" "localhost") "moved"] [$DST_URL "moved back"]] {
    let mv = (at-prompt ($env_test | reject BW_NOINTERACTION | merge {NODEWARDEN_URL: $move.0}) $base $vault "unlock" [
      ["client_id:" $key.client_id] ["client_secret:" $key.client_secret] ["Master password:" $PW]])
    let now = (with-env {BITWARDENCLI_APPDATA_DIR: $dst_dir} { ^bw status | complete | get stdout | from json | get serverUrl | str trim -c '/' })
    let ms = (with-env $env_test { do { cd $base; ^fnox get BW_SESSION } | complete | get stdout | str trim })
    let mg = (reads ($env_test | merge {VAULT_TARGET_SESSION: $ms}) ($root | path join "proj-a") A_ONLY "")
    if not ($mv.stdout =~ 'NodeWarden moved from') or $now != $move.0 or $mg.exit_code != 0 or ($mg.stdout | str trim) != "a-only-value" {
      $fails = ($fails | append $"NodeWarden ($move.1) to ($move.0): the command line did not follow \(it is on ($now)\), or proj-a cannot read A_ONLY")
    }
  }

  # A fresh Mac: no fnox config, command line never signed in. `mise run setup`
  # (the real script) connects it: API key, master password, then every project reads.
  let fresh = (mktemp -d)
  let fresh_env = ($env_test | reject BW_NOINTERACTION | merge {FNOX_CONFIG_DIR: ($fresh | path join "fnox"),
    NODEWARDEN_BW_DIR: ($fresh | path join "bw"), BITWARDENCLI_APPDATA_DIR: ($fresh | path join "bw"),
    VAULT_KEYCHAIN_SERVICE: $"($KC)-fresh", VAULT_FNOX_DAEMON: "false"})
  let app_q = (if ("/Applications/Bitwarden.app" | path exists) { [] } else { [["Install it?" "n"]] })
  let su = (at-prompt $fresh_env $base $vault "" ([["client_id:" $key.client_id] ["client_secret:" $key.client_secret] ["Master password:" $PW]] | append $app_q) --script setup.sh)
  let fcfg = (open --raw ($fresh | path join "fnox/config.toml"))
  let fs = (with-env $fresh_env { do { cd $base; ^fnox get BW_SESSION } | complete | get stdout | str trim })
  let fg = (reads ($fresh_env | merge {VAULT_TARGET_SESSION: $fs}) ($root | path join "proj-a") A_ONLY "")
  if $su.exit_code != 0 or not ($su.stdout =~ 'This Mac is set up') { $fails = ($fails | append $"mise run setup on a fresh Mac failed \(exit ($su.exit_code)\): see .wrangler/selftest/prompt-transcript.log") }
  if ($fcfg =~ '\[providers\.(shared|bitwarden)\]') or not ($fcfg =~ 'prompt_auth = false') or not ($fcfg =~ $'service = "($KC)-fresh"') { $fails = ($fails | append "setup on a fresh Mac did not write a complete fnox config") }
  if not ($fcfg =~ '(?m)^BW_SESSION = \{[^}\n]*env = false') { $fails = ($fails | append "setup on a fresh Mac lets fnox exec hand BW_SESSION to every command (no env = false)") }
  if $fg.exit_code != 0 or ($fg.stdout | str trim) != "a-only-value" { $fails = ($fails | append $"after setup on a fresh Mac, proj-a cannot read A_ONLY: ($fg.stderr | lines | where {|l| $l !~ 'NODE_TLS|trace-warnings' } | last 4 | str join ' / ')") }
  with-env {BITWARDENCLI_APPDATA_DIR: ($fresh | path join "bw"), NODE_TLS_REJECT_UNAUTHORIZED: "0"} { ^bw logout | complete | ignore }
  do -i { ^security delete-generic-password -s $"($KC)-fresh" -a BW_SESSION } | complete | ignore
  rm -rf $fresh

  # signing in again ended the earlier session: use the current one from here on
  let ds = (with-env $env_test { do { cd $base; ^fnox get BW_SESSION } | complete | get stdout | str trim })
  let t = ($env_test | merge {VAULT_TARGET_SESSION: $ds})

  # re-running is safe: nothing copied twice, nothing left to switch
  # the old vault signed in again: still nothing to copy (renamed ones included)
  with-env {BITWARDENCLI_APPDATA_DIR: $src_dir, NODE_TLS_REJECT_UNAUTHORIZED: "0"} { ^bw logout | complete | ignore }
  let ss2 = (login $src_dir $SRC_URL)
  let again = (with-env ($t | merge {VAULT_SOURCE_SESSION: $ss2}) { do { cd $base; ^nu $vault setup } | complete })
  if not ($again.stdout =~ 'copied: 0') { $fails = ($fails | append "second setup run copied something again") }
  if ($again.exit_code != 0) { $fails = ($fails | append "second setup run failed") }
  let dup = (bwj $dst_dir $ds list items | each {|i| $i | upsert folderId ($i.folderId? | default null) } | group-by name | transpose k v | where {|g| ($g.v | length) > 1 })
  if ($dup | is-not-empty) { $fails = ($fails | append $"duplicates after re-run: ($dup.k | str join ', ')") }

  print "  │ rewritten remy-test/fnox.toml:"
  print (open --raw ($root | path join "remy-test/fnox.toml") | lines | each {|l| $"  │   ($l)" } | str join "\n")

  # ── clean up the test world
  for d in [$src_dir $dst_dir] { with-env {BITWARDENCLI_APPDATA_DIR: $d, NODE_TLS_REJECT_UNAUTHORIZED: "0"} { ^bw logout | complete | ignore } }
  for a in [BW_SESSION KC_ONLY KC_PTR_ACCT] { do -i { ^security delete-generic-password -s $KC -a $a } | complete | ignore }
  rm -rf $base

  print ""
  if (real-state) != $real_before {
    $fails = ($fails | append "this Mac's real NodeWarden session or command-line data changed during the self-test (unless you ran vault:unlock meanwhile, the test leaked out of its sandbox)")
  }
  if ($fails | is-empty) { print "✓ self-test passed: copy, folders, website login, note, keychain secret, keychain placeholder, partial-name check, switch-over, profiles, vault:set, vault:rename, lock/unlock, signing in again, moving address, setting up a fresh Mac and re-run all work" } else {
    for f in $fails { print $"✗ ($f)" }
    exit 1
  }
}
