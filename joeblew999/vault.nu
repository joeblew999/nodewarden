#!/usr/bin/env nu
# NodeWarden: the one password vault for every joeblew999 project.
# Run only through the mise tasks (`mise tasks | grep vault:`).
# Secret values are never printed: only names, folders and counts.
#
# Folders in NodeWarden:
#   Shared              secrets used by more than one project
#   Projects/<repo>     secrets used by one project
#   Remy Sport/Dev      secrets used only by remy-* projects
#   Remy Sport/Social   social media logins, saved from the browser
#   Unused              old fnox secrets that no project lists any more
#   (anything else)     website logins keep the folder they had
#
# Each project's fnox.toml reads shared secrets through the global "shared"
# provider (~/.config/fnox/config.toml) and its own through a "project"
# provider pointing at its folder. A project gets only what it lists.

# fnox, when it sees a terminal, offers to run `bw unlock` if a read fails, and
# waits for y/n. Every fnox call here captures its output, so that question
# would be invisible and the task would hang: fnox here never asks.
$env.FNOX_NON_INTERACTIVE = "1"

const SHARED = "Shared"
const UNUSED = "Unused"
const PROJECTS = "Projects"
const REMY = "Remy Sport"
const REMY_DEV = "Remy Sport/Dev"
const REMY_SOCIAL = "Remy Sport/Social"
const OLD_FOLDER = "fnox-secrets"            # the bitwarden.com folder fnox used before
const KEEP_IN_KEYCHAIN = ["BW_SESSION"]      # the vault session itself can't live in the vault
const RETIRED = ["vault" "orangevault" "orangevault-admin" "wingpost-fly" "remy-video"]   # retired projects: skipped (their secrets stay in NodeWarden)
const PROFILE = "NodeWarden"                 # fnox bw profile: "<config dir>/Bitwarden CLI NodeWarden"

def projects-root [] { $env.VAULT_PROJECTS_ROOT? | default ($env.HOME | path join "workspace/go/src/github.com/joeblew999") }
# Checkouts outside projects-root whose secrets live in NodeWarden too, such as
# someone else's repo cloned to run here: VAULT_EXTRA_REPOS in joeblew999/local.env
# (this Mac only), absolute paths separated by ":". Each is known by its folder
# name, as the repos in projects-root are, so its own folder is Projects/<name>.
def extra-repos [] {
  $env.VAULT_EXTRA_REPOS? | default "" | split row ":" | each {|p| $p | str trim } | where {|p| $p != "" }
  | each {|p| $p | path expand } | where {|p| $p | path exists }
}
def repo-dir [repo: string] {
  extra-repos | where {|d| ($d | path basename) == $repo } | get -o 0 | default (projects-root | path join $repo)
}
# Every folder that may hold a project: projects-root's, then the extra ones.
def candidate-dirs [] {
  ls -a (projects-root) | where type == dir | get name | append (extra-repos) | uniq | sort
}
def fnox-dir [] { $env.FNOX_CONFIG_DIR? | default ($env.HOME | path join ".config/fnox") }
def global-config [] { fnox-dir | path join "config.toml" }
def target-dir [] { $env.NODEWARDEN_BW_DIR }
def source-dir [] { $env.VAULT_SOURCE_DIR? | default ($env.HOME | path join "Library/Application Support/Bitwarden CLI") }
def keychain-service [] { open (global-config) | get -o providers.keychain.service | default "fnox" }

# ── Reading the projects ─────────────────────────────────────────────────────

def is-record [v: any] { ($v | describe) starts-with "record" }

# vault: read from NodeWarden. keychain: still in the macOS keychain (moves to
# NodeWarden). keep: stays in the keychain. other: another store; left alone.
def spec-kind [spec: any, provs: record] {
  if not (is-record $spec) { return "other" }
  let cols = ($spec | columns)
  if ("keychain" in $cols) and ("provider" not-in $cols) { return "keychain" }
  let p = ($spec | get -o provider)
  if $p == null { return "other" }
  let t = ($provs | get -o $p | get -o type)
  if $t == "bitwarden" { "vault" } else if $t == "keychain" { "keychain" } else { "other" }
}

def spec-item [key: string, spec: any] {
  if (is-record $spec) { $spec | get -o value | default ($spec | get -o keychain) | default $key } else { $key }
}

def secrets-of [s: any, profile: string] {
  if not (is-record $s) { return [] }
  $s | transpose key spec | each {|e| $e | insert profile $profile }
}

def project-dirs [] {
  candidate-dirs | where {|d|
    ($d | path join "fnox.toml" | path exists) and (($d | path basename) not-in $RETIRED)
  }
}

# Every secret entry of one project: repo, profile, key, item, kind, provider.
def repo-entries [d: string, gprovs: record] {
  let repo = ($d | path basename)
  let cfg = (try { open ($d | path join "fnox.toml") } catch { print -e $"  ! ($repo)/fnox.toml does not parse; skipped"; {} })
  cfg-entries $repo $cfg $gprovs
}

def cfg-entries [repo: string, cfg: record, gprovs: record] {
  let provs = ($gprovs | merge ($cfg | get -o providers | default {}))
  let top = (secrets-of ($cfg | get -o secrets) "")
  let profs = ($cfg | get -o profiles | default {} | transpose name body | each {|p| secrets-of ($p.body | get -o secrets) $p.name } | flatten)
  $top | append $profs | each {|e|
    let item = (spec-item $e.key $e.spec)
    let kind = (spec-kind $e.spec $provs)
    {repo: $repo, profile: $e.profile, key: $e.key, item: $item,
     kind: (if $item in $KEEP_IN_KEYCHAIN { "keep" } else { $kind }),
     provider: (if (is-record $e.spec) { $e.spec | get -o provider } else { null })}
  }
}

# Every secret entry of every project.
def entries [] {
  let gprovs = (open (global-config) | get -o providers | default {})
  project-dirs | each {|d| repo-entries $d $gprovs } | flatten
}

def folder-for [repos: list<string>] {
  if ($repos | all {|r| $r starts-with "remy-" }) { $REMY_DEV } else if ($repos | length) == 1 { $"($PROJECTS)/($repos | first)" } else { $SHARED }
}

def project-folder [repo: string] {
  if ($repo starts-with "remy-") { $REMY_DEV } else { $"($PROJECTS)/($repo)" }
}

# Where each secret the projects use lives in NodeWarden.
def make-plan [] {
  entries | where kind in ["vault" "keychain"] | group-by item | transpose item rows | each {|g|
    let repos = ($g.rows | get repo | uniq | sort)
    {item: $g.item, folder: (folder-for $repos), repos: $repos}
  } | sort-by folder item
}

def folder-of [plan: list, item: string] { $plan | where item == $item | get -o 0.folder }

# ── Rewriting fnox.toml files ────────────────────────────────────────────────

def provider-block [folder: string] {
  [
    "[providers.project]"
    $"# This project's own secrets: the \"($folder)\" folder in NodeWarden."
    'type    = "bitwarden"'
    $"profile = \"($PROFILE)\""
    $"folder  = \"($folder)\""
    ""
  ]
}

def rewrite-project [text: string, repo: string, plan: list, provs: record] {
  mut out = []
  mut section = ""
  mut dropping = false
  mut uses_project = false
  for line in ($text | lines) {
    let h = ($line | parse -r '^\s*\[(?<name>[^\]]+)\]')
    if ($h | is-not-empty) {
      $section = ($h | first | get name | str trim)
      $dropping = ($section == "providers.bitwarden")
      if not $dropping { $out = ($out | append $line) }
      continue
    }
    if $dropping {
      if ($line =~ '^\s*[a-z_]+\s*=') { continue }
      $dropping = false
    }
    if ($section == "secrets") or ($section =~ '^profiles\.[^.]+\.secrets$') {
      let m = ($line | parse -r '^(?<pre>\s*(?<key>[A-Za-z0-9_]+)\s*=\s*)\{(?<body>.*)\}(?<post>\s*(#.*)?)$')
      if ($m | is-not-empty) {
        let m = ($m | first)
        let spec = (try { $"x = {($m.body)}" | from toml | get x } catch { null })
        let kind = (spec-kind $spec $provs)
        let item = (spec-item $m.key $spec)
        if ($kind in ["vault" "keychain"]) and ($item not-in $KEEP_IN_KEYCHAIN) {
          let p = if (folder-of $plan $item) == $SHARED { "shared" } else { "project" }
          if $p == "project" { $uses_project = true }
          let body = if "provider" in ($spec | columns) {
            $m.body | str replace -r 'provider\s*=\s*"[^"]*"' $"provider = \"($p)\""
          } else {
            $m.body | str replace -r 'keychain\s*=\s*' $"provider = \"($p)\", value = "
          }
          $out = ($out | append $"($m.pre){($body)}($m.post)")
          continue
        }
      }
    }
    $out = ($out | append $line)
  }
  if $uses_project {
    let block = (provider-block (project-folder $repo))
    let have = ($out | enumerate | where {|r| $r.item =~ '^\s*\[providers\.project\]' } | get -o 0.index)
    # Already right (whatever a formatter did to its spacing): leave it exactly as it is.
    let cur = ($provs | get -o project)
    let right = ($cur != null) and ($cur.type? == "bitwarden") and ($cur.profile? == $PROFILE) and ($cur.folder? == (project-folder $repo))
    if $have != null and $right {
    } else if $have != null {
      let rest = ($out | skip ($have + 1))
      let n = ($rest | take while {|l| not ($l =~ '^\s*\[') and ($l | str trim | is-not-empty) } | length)
      $out = ($out | take $have | append ($block | drop 1) | append ($rest | skip $n))
    } else {
      let first = ($out | enumerate | where {|r| $r.item =~ '^\s*\[(secrets|profiles\.)' } | get -o 0.index)
      # Keep a comment paragraph that introduces that section attached to it
      # (unless the paragraph is the file's own header at the top).
      let at = if $first == null { null } else {
        let above = ($out | first $first | reverse | take while {|l| $l =~ '^\s*#' } | length)
        if $above > 0 and $above < $first { $first - $above } else { $first }
      }
      $out = if $at == null { $out | append "" | append $block } else { $out | take $at | append $block | append ($out | skip $at) }
    }
  }
  ($out | str join "\n") + "\n"
}

# In a terminal, fnox's first try at a read has no session yet, so it would stop
# and ask "Run `bw unlock` to authenticate?" before its retry with the session
# kept in the keychain. prompt_auth = false skips the question; if NodeWarden
# really is locked the read fails and `mise run vault:unlock` fixes it.
def no-auth-prompt [text: string] {
  if ($text =~ '(?m)^\s*prompt_auth\s*=') { return $text }
  ([
    "# Never stop to ask \"Run `bw unlock`?\": reads use the NodeWarden session kept"
    "# in the keychain. If NodeWarden is locked: mise run vault:unlock"
    "prompt_auth = false"
    ""
  ] | str join "\n") + "\n" + $text
}

# The global fnox config holds only how this Mac gets into NodeWarden. Where
# secrets live is each project's business: its fnox.toml defines "shared" and
# "project" itself. So this drops the old bitwarden.com provider and the
# "shared" provider (with the comment lines setup once wrote above it).
def rewrite-global [text: string] {
  let text = (no-auth-prompt $text)
  let ours = [
    "# NodeWarden (bw profile \"NodeWarden\"): secrets used by several projects."
    "# Each project reads its own folder through a \"project\" provider in its fnox.toml."
  ]
  mut out = []
  mut dropping = false
  for line in ($text | lines) {
    if ($line =~ '^\s*\[providers\.(bitwarden|shared)\]') { $dropping = true; continue }
    if $dropping {
      if ($line =~ '^\s*[a-z_]+\s*=') { continue }
      $dropping = false
    }
    if $line in $ours { continue }
    $out = ($out | append $line)
  }
  # A session line written before env = false: fnox exec handed it to every command.
  (($out | str join "\n") + "\n") | str replace -r '(?m)^(\s*BW_SESSION\s*=\s*\{\s*provider\s*=\s*"keychain"\s*,\s*value\s*=\s*"BW_SESSION")\s*\}' '${1}, env = false }'
}

# The global fnox config a Mac needs to read from NodeWarden: never ask to
# unlock, the vault session in the keychain, and the daemon that keeps resolved
# values between commands. Keeps whatever else is there.
def ensure-global [text: string] {
  mut t = (rewrite-global $text)
  if not ($t =~ '(?m)^\s*\[providers\.keychain\]') {
    let service = ($env.VAULT_KEYCHAIN_SERVICE? | default "fnox")   # the self-test uses its own
    $t = $t + $"\n[providers.keychain]\ntype = \"keychain\"\nservice = \"($service)\"\n"
  }
  if not ($t =~ '(?m)^\s*BW_SESSION\s*=') {
    let line = 'BW_SESSION = { provider = "keychain", value = "BW_SESSION", env = false }  # used to reach NodeWarden, never passed to commands'
    $t = (if ($t =~ '(?m)^\s*\[secrets\]') { $t | str replace -r '(?m)^(\s*\[secrets\]\s*)$' $"$1\n($line)" } else { $t + $"\n# Only the vault session is global: each project lists its own secrets.\n[secrets]\n($line)\n" })
  }
  if not ($t =~ '(?m)^\s*\[daemon\]') {
    let on = ($env.VAULT_FNOX_DAEMON? | default "true")   # the self-test turns it off: the daemon is shared Mac-wide
    $t = $t + $"\n# Bitwarden reads take seconds each; the daemon keeps resolved values in memory between commands.\n# After rotating a secret: mise run vault:lock, then vault:unlock\n[daemon]\nenabled = ($on)\nshare_across_commands = true\nsocket_scope = \"user\"\nidle_timeout = \"8h\"\n"
  }
  $t
}

# Every file the switch to NodeWarden changes: {path, old, new}.
def planned-changes [plan: list] {
  let gpath = (global-config)
  let gprovs = (open $gpath | get -o providers | default {})
  let repos = ($plan | get repos | flatten | uniq | sort)
  let projects = ($repos | each {|repo|
    let f = (repo-dir $repo | path join "fnox.toml")
    let text = (open --raw $f)
    let provs = ($gprovs | merge (open $f | get -o providers | default {}))
    {path: $f, old: $text, new: (standardize-text ($f | path dirname) (rewrite-project $text $repo $plan $provs) $gprovs)}
  })
  let gtext = (open --raw $gpath)
  $projects | append {path: $gpath, old: $gtext, new: (rewrite-global $gtext)} | where {|c| $c.old != $c.new }
}

def short [p: string] { $p | str replace $env.HOME "~" }

# ── Bitwarden CLI helpers (one data dir per account) ─────────────────────────

def --wrapped bwx [dir: string, session: string, ...args: string] {
  with-env {BITWARDENCLI_APPDATA_DIR: $dir, BW_SESSION: $session, BW_NOINTERACTION: "true"} { ^bw ...$args }
}

# Pipes input to bw (creates and edits); returns {stdout, stderr, exit_code}.
# stdout is never printed. NodeWarden allows 200 API requests a minute; when it
# answers "Try again in N seconds" this waits that long and tries again.
def --wrapped bwx-in [dir: string, session: string, ...args: string] {
  let input = $in
  mut tries = 0
  loop {
    let r = (with-env {BITWARDENCLI_APPDATA_DIR: $dir, BW_SESSION: $session, BW_NOINTERACTION: "true"} { $input | ^bw ...$args | complete })
    let wait = ($r.stderr | parse -r 'Try again in (?<s>\d+) seconds' | get -o 0.s)
    if $r.exit_code == 0 or $wait == null or $tries >= 20 { return $r }
    if $tries == 0 { print $"    … NodeWarden asks to slow down; waiting ($wait)s" }
    $tries += 1
    sleep ((($wait | into int) + 1) * 1sec)
  }
}

# bw leaves out empty fields (no folder, no organization) on some items.
def --wrapped items-of [dir: string, session: string, ...args: string] {
  bwx $dir $session list items ...$args | from json | each {|i| $i | upsert organizationId ($i.organizationId? | default null) | upsert folderId ($i.folderId? | default null) }
}

def status-of [dir: string, session: string] {
  with-env {BITWARDENCLI_APPDATA_DIR: $dir, BW_SESSION: $session} { ^bw status | from json }
}

def keychain-session [] {
  do -i { ^fnox get BW_SESSION } | complete | get stdout | str trim
}

def same-url [a: any, b: string] { ($a | default "" | str trim -r -c "/") == ($b | str trim -r -c "/") }

# The session vault-session.sh unlocked (it does all the prompting, in
# plain sh, so your keyboard reaches bw). Checked before use.
def preset-session [dir: string, label: string, preset: any] {
  if ($preset | is-not-empty) and ((status-of $dir $preset).status == "unlocked") { return $preset }
  error make {msg: $"($label) is not unlocked. Run this through mise run vault:setup or vault:unlock."}
}

# The unlocked NodeWarden session from the keychain, or a clear error.
def session-or-fail [] {
  let s = (keychain-session)
  if ($s | is-empty) or ((status-of (target-dir) $s).status != "unlocked") {
    error make {msg: "NodeWarden is locked on this Mac: mise run vault:unlock"}
  }
  $s
}

# Projects read from NodeWarden once the global config holds the vault session
# and no longer has the old bitwarden.com provider.
def switched [] {
  let t = (try { open --raw (global-config) } catch { "" })
  (not ($t =~ '(?m)^\s*\[providers\.bitwarden\]')) and ($t =~ '(?m)^\s*BW_SESSION\s*=')
}

# Creates any missing folder (parents first); returns table name, id.
def ensure-folders [dir: string, session: string, names: list] {
  let wanted = ($names | where {|n| $n != null } | each {|f|
    let parts = ($f | split row "/")
    1..($parts | length) | each {|n| $parts | first $n | str join "/" }
  } | flatten | uniq | sort-by {|f| $f | split row "/" | length })
  mut have = (bwx $dir $session list folders | from json | where id != null | select name id)
  for f in $wanted {
    if ($have | where name == $f | is-empty) {
      let r = ({name: $f} | to json -r | encode base64 | bwx-in $dir $session create folder)
      if $r.exit_code != 0 { error make {msg: $"could not create folder ($f): ($r.stderr | str trim)"} }
      $have = ($have | append {name: $f, id: ($r.stdout | from json | get id)})
      print $"    + folder ($f)"
    }
  }
  $have
}

def folder-id [folders: list, name: any] {
  if $name == null { null } else { $folders | where name == $name | get 0.id }
}

def login-item [name: string, value: string, folder_id: string] {
  {type: 1, name: $name, notes: null, favorite: false, reprompt: 0, fields: [], folderId: $folder_id,
   login: {username: null, password: $value, totp: null, uris: []}}
}

# Values fnox kept in the macOS keychain (service "fnox"), read through fnox itself
# so macOS doesn't ask about another program. Returns table item, value.
# Values kept in the macOS keychain. rows: {item, service, account}; returns {item, value}.
def keychain-lookup [rows: list] {
  if ($rows | is-empty) { return [] }
  $rows | group-by service | transpose service grp | each {|g|
    let dir = (mktemp -d)
    let secrets = ($g.grp | reduce -f {} {|r, acc| $acc | upsert $r.item {provider: "kc", value: $r.account} })
    {providers: {kc: {type: "keychain", service: $g.service}}, secrets: $secrets} | to toml | save ($dir | path join "fnox.toml")
    let found = ($g.grp | each {|r|
      let x = (do { cd $dir; ^fnox --no-daemon get $r.item } | complete)
      if $x.exit_code == 0 and ($x.stdout | str trim | is-not-empty) { {item: $r.item, value: ($x.stdout | str replace -r '\n$' '')} } else { null }
    } | compact)
    rm -rf $dir
    $found
  } | flatten
}

# What a keychain entry holds, read through fnox: "empty", "a value", or the
# error. The value itself is never returned or printed.
def keychain-probe [service: string, account: string] {
  let dir = (mktemp -d)
  {providers: {kc: {type: "keychain", service: $service}}, secrets: {PROBE: {provider: "kc", value: $account}}} | to toml | save ($dir | path join "fnox.toml")
  let x = (do { cd $dir; ^fnox --no-daemon get PROBE } | complete)
  rm -rf $dir
  if $x.exit_code != 0 { return $"unreadable \(($x.stderr | str trim | lines | where {|l| $l | str trim | is-not-empty } | last | default '' | str substring 0..160)\)" }
  if ($x.stdout | str trim | is-empty) { "empty" } else { "a value" }
}

def keychain-values [names: list<string>] {
  keychain-lookup ($names | each {|n| {item: $n, service: (keychain-service), account: $n} })
}

# NodeWarden's items and folders for explaining failed reads, or null when locked.
def nodewarden-index [] {
  let s = (keychain-session)
  if ($s | is-empty) or ((status-of (target-dir) $s).status != "unlocked") { return null }
  bwx (target-dir) $s sync | ignore
  {items: (items-of (target-dir) $s), folders: (bwx (target-dir) $s list folders | from json | where id != null | select id name)}
}

# Why one secret can't be read. Names, folders and item types only, never values.
def why-unreadable [cfg: record, key: string, entry: any, nw: any] {
  if not (is-record $entry) { return "its fnox.toml entry is not a { provider, value } table" }
  let prov = ($entry.provider? | default ($cfg.default_provider? | default ""))
  if $prov not-in ["shared" "project"] { return $"read through provider '($prov)', not NodeWarden" }
  let folder = if $prov == "shared" { $SHARED } else { $cfg | get -o providers.project.folder | default "?" }
  let ref = ($entry.value? | default "" | parse -r '^(?<item>[^/]*)(?:/(?<field>.+))?$' | get -o 0)
  if $ref == null or ($ref.item | is-empty) { return "no item name (value) in its fnox.toml entry" }
  let field = ($ref.field? | default "" | if ($in | is-empty) { "password" } else { $in })
  if $nw == null { return "NodeWarden is locked: mise run vault:unlock" }
  let named = ($nw.items | where name == $ref.item)
  if ($named | is-empty) {
    # Same secret saved under another name? Names that end in the key or the item name.
    let tails = ([$key $ref.item] | uniq | where {|t| ($t | str length) >= 6 })
    let alike = ($nw.items | where {|i| $tails | any {|t| ($i.name | str ends-with $t) or ($t | str ends-with $i.name) and ($i.name | str length) >= 6 } }
      | each {|i| $"($i.name) \(($nw.folders | where id == $i.folderId | get -o 0.name | default 'no folder')\)" } | uniq | first 4)
    let hint = if ($alike | is-empty) { "" } else { $"; similar names in NodeWarden: ($alike | str join ', ')" }
    return $"no item ($ref.item) in NodeWarden: mise run vault:set ($ref.item)($hint)"
  }
  let fid = ($nw.folders | where name == $folder | get -o 0.id)
  let here = ($named | where folderId == $fid)
  if ($here | is-empty) {
    let where_now = ($named | each {|i| $nw.folders | where id == $i.folderId | get -o 0.name | default "no folder" } | uniq | str join ", ")
    return $"($ref.item) is in ($where_now), not in ($folder)"
  }
  if ($here | length) > 1 { return $"($here | length) items named ($ref.item) in ($folder); keep one" }
  let i = $here.0
  let custom = ($i.fields? | default [] | where {|f| ($f.value? | is-not-empty) } | get -o name | default [])
  let value = match $field {
    "password" => ($i | get -o login.password)
    "username" => ($i | get -o login.username)
    "totp" => ($i | get -o login.totp)
    "notes" => ($i.notes? | default null)
    "uri" | "url" => ($i | get -o login.uris.0.uri)
    _ => ($i.fields? | default [] | where name == $field | get -o 0.value)
  }
  if ($value | is-empty) {
    let kind = match ($i.type? | default 0) { 1 => "login", 2 => "secure note", 3 => "card", 4 => "identity", 5 => "SSH key", _ => "item" }
    let has = ([]
      | append (if ($i | get -o login.password | is-not-empty) { ["password"] } else { [] })
      | append (if ($i | get -o login.username | is-not-empty) { ["username"] } else { [] })
      | append (if ($i.notes? | is-not-empty) { ["notes"] } else { [] })
      | append ($custom | each {|n| $"field '($n)'" }))
    let has_text = if ($has | is-empty) { "nothing filled in" } else { $"it has: ($has | str join ', ')" }
    # Items an older tool made as pointers to a macOS keychain entry (no value of their own).
    let svc = ($i.fields? | default [] | where name == "fnox_service" | get -o 0.value)
    let acct = ($i.fields? | default [] | where name == "fnox_account" | get -o 0.value)
    let ptr = if ($svc | is-not-empty) {
      $"; it points at keychain service '($svc)', account '($acct)', which holds: (keychain-probe $svc ($acct | default $ref.item))"
    } else { "" }
    return $"($ref.item) in ($folder) is a ($kind) with an empty ($field); ($has_text)($ptr)"
  }
  $"($ref.item) is in ($folder) with a ($field), yet fnox could not read it"
}

# When no item has the exact name, fnox uses any item in the folder whose name
# contains it (WINGPOST_MCP_TOKEN_CLAUDE_CODE → ..._FAKE). Returns the names it
# would read instead, or null when the exact item is there (or can't be told).
def stand-in [cfg: record, entry: any, nw: any] {
  if $nw == null or not (is-record $entry) { return null }
  let prov = ($entry.provider? | default ($cfg.default_provider? | default ""))
  if $prov not-in ["shared" "project"] { return null }
  let folder = if $prov == "shared" { $SHARED } else { $cfg | get -o providers.project.folder | default "?" }
  let item = ($entry.value? | default "" | split row "/" | first)
  if ($item | is-empty) { return null }
  let fid = ($nw.folders | where name == $folder | get -o 0.id)
  let here = ($nw.items | where folderId == $fid)
  if ($here | where name == $item | is-not-empty) { return null }
  let alike = ($here | where {|i| $i.name | str contains -i $item } | get name)
  if ($alike | is-empty) { null } else { $alike }
}

# Reads every secret each project lists, through fnox, exactly as the project would.
def check-all [only: any] {
  let nw = (nodewarden-index)
  mut out = []
  for d in (project-dirs) {
    let repo = ($d | path basename)
    if $only != null and $repo != $only { continue }
    let cfg = (try { open ($d | path join "fnox.toml") } catch { {} })
    let top = ($cfg | get -o secrets | default {} | transpose key entry | each {|e| {profile: null, key: $e.key, entry: $e.entry} })
    let profs = ($cfg | get -o profiles | default {} | transpose name body | each {|p|
      $p.body | get -o secrets | default {} | transpose key entry | each {|e| {profile: $p.name, key: $e.key, entry: $e.entry} }
    } | flatten)
    let all = ($top | append $profs)
    let failed = ($all | each {|e|
      let name = (if $e.profile == null { $e.key } else { $"($e.profile)/($e.key)" })
      let r = (do { cd $d; if $e.profile == null { ^fnox get $e.key } else { ^fnox -P $e.profile get $e.key } } | complete)
      if $r.exit_code != 0 { return {name: $name, why: (why-unreadable $cfg $e.key $e.entry $nw)} }
      let sub = (stand-in $cfg $e.entry $nw)
      if $sub == null { return null }
      let item = ($e.entry.value? | default "" | split row "/" | first)
      {name: $name, why: $"no item named ($item), so fnox reads ($sub | str join ', ') instead \(it falls back to a name containing the one asked for\): mise run vault:set ($item)"}
    } | compact)
    $out = ($out | append {repo: $repo, total: ($all | length), failed: $failed})
  }
  $out
}

def print-check [res: list] {
  for r in $res {
    if $r.total == 0 { print $"  - ($r.repo): lists no secrets"; continue }
    if ($r.failed | is-empty) { print $"  ✓ ($r.repo): all ($r.total) readable"; continue }
    print $"  ✗ ($r.repo): cannot read ($r.failed | get name | str join ', ')"
    for f in $r.failed { print $"      ($f.name): ($f.why)" }
  }
}

# ── Audit: every repo against the one rule ───────────────────────────────────
# The rule: a repo's secrets are listed in its fnox.toml and live in NodeWarden;
# its fnox.toml itself says which folders they come from ("shared" = Shared,
# "project" = its own); something in the repo reads them through fnox; no .env
# or .dev.vars file holds secrets. The global fnox config holds only how this
# Mac gets into NodeWarden. Reads names only, never values; changes nothing.

const SECRET_FILES = [".env" ".env.local" ".env.secrets" ".dev.vars"]
# Values a repo's own setup makes on this Mac and keeps in its .env/.dev.vars:
# throwaway, different in every checkout, never copied from NodeWarden, so not
# vault secrets (the owner, 2026-12-17). The audit leaves these names alone in
# that repo; a real secret there is still flagged. What makes each:
#   remy-sport, remy-sport-void: the old `bun run setup` (a random BETTER_AUTH_SECRET,
#     a VAPID pair, TEST_OTP = the demo code committed in src/shared/environment.ts);
#     the relay tokens: `vp run live` (scripts/live.ts)
#   remy-auth: `vp run local` (apps/remy-auth/scripts/local.ts), a random one
#   cloudflare-ping: a random one for `vp preview` (its README)
#   affiliate-tracking: `vp run setup` (examples/scripts/setup.ts)
const LOCAL_ONLY = {
  "remy-sport": ["BETTER_AUTH_SECRET" "TEST_OTP" "VAPID_PRIVATE_KEY" "MOQ_RELAY_TOKEN" "MOQ_RELAY_TOKEN_SUBSCRIBE"]
  "remy-sport-void": ["BETTER_AUTH_SECRET" "TEST_OTP" "VAPID_PRIVATE_KEY"]
  "remy-auth": ["BETTER_AUTH_SECRET"]
  "cloudflare-ping": ["BETTER_AUTH_SECRET"]
  "affiliate-tracking": ["HUB_ADMIN_PASSWORD"]
}
# The vault's own login. fnox needs BW_SESSION to read NodeWarden, but a command
# run through fnox exec must never get it: with the bw data folder it decrypts
# the whole vault. Nor the API key. `env = false` keeps a secret out of exec.
const VAULT_LOGIN = ["BW_SESSION" "BW_CLIENTID" "BW_CLIENTSECRET"]
const NOT_SECRET = '(?i)(_name$|public)'   # a token's name, a public key
const SECRETISH = '(?i)(secret|token|passw|_pass(_[a-z])?$|private|_key$|_key_|apikey|credential|otp$)'

# Git repos, and any other folder with a fnox.toml (which then isn't in a repo).
def all-repos [] {
  candidate-dirs | where {|d|
    ($d | path join ".git" | path exists) or ($d | path join "fnox.toml" | path exists)
  }
}

def problem [what: string, fix: string] { {what: $what, fix: $fix} }

# The vault-login secrets a fnox config would hand to every command fnox exec runs.
def login-passed [cfg: record] {
  let top = ($cfg | get -o secrets | default {})
  let profs = ($cfg | get -o profiles | default {} | values | each {|p| $p | get -o secrets | default {} })
  [$top] | append $profs | each {|s|
    $s | transpose key spec | where {|e| ($e.key in $VAULT_LOGIN) and (not (is-record $e.spec) or (($e.spec | get -o env) != false)) } | get key
  } | flatten | uniq
}

# Variable names in a dotenv-style file.
def env-names [f: string] {
  open --raw $f | lines | parse -r '^\s*(?:export\s+)?(?<n>[A-Za-z_][A-Za-z0-9_]*)\s*=' | get n | uniq
}

# Whether anything in the repo, besides fnox.toml and docs, reads secrets through fnox.
def reads-fnox [d: string] {
  let skip = ([".git" "node_modules" "target" "dist" ".wrangler" ".venv" "vendor"] | each {|x| $"--exclude-dir=($x)" })
  (do { ^grep -rqIE --exclude=fnox.toml --exclude=*.md ...$skip '(fnox[[:space:]]+(exec|get|export|env|run)|"fnox",[[:space:]]*\[?[[:space:]]*"(exec|get|export|env|run)")' $d } | complete).exit_code == 0
}

# Files in the repo (not docs, not fnox.toml) with a command that saves a secret
# to the macOS keychain, as a shell command or as a program's exec arguments
# ("fnox", "set", … "keychain"). Allowed: the vault session itself (BW_SESSION),
# and a line marked "vault:allow-keychain" with the reason (e.g. a test's own keychain).
def keychain-writers [d: string] {
  let skip = ([".git" "node_modules" "target" "dist" ".wrangler" ".venv" "vendor"] | each {|x| $"--exclude-dir=($x)" })
  let r = (do { ^grep -rInE --exclude=fnox.toml --exclude=*.md ...$skip '(fnox[[:space:]]+set[^#]*-p[[:space:]]*keychain|security[[:space:]]+add-generic-password|"fnox",[[:space:]]*\[?[[:space:]]*"set"[^#]*"keychain"|"security",[[:space:]]*"add-generic-password")' $d } | complete)
  $r.stdout | lines | where {|l| not ($l =~ 'BW_SESSION|vault:allow-keychain') } | each {|l| $l | split row ":" | first | path relative-to $d } | uniq
}

def audit-files [d: string, listed: list] {
  let local = ($LOCAL_ONLY | get -o ($d | path basename) | default [])
  let top = ($SECRET_FILES | each {|name|
    let f = ($d | path join $name)
    if not ($f | path exists) { return null }
    let secret = (env-names $f | where {|n| ($n =~ $SECRETISH) and not ($n =~ $NOT_SECRET) and ($n not-in $local) })
    if ($secret | is-empty) { return null }
    let tracked = ((do { ^git -C $d ls-files --error-unmatch $name } | complete).exit_code == 0)
    let note = if $tracked { " (and the file is committed to git!)" } else { "" }
    let own = ($secret | where {|n| $n not-in $listed })
    if ($own | is-empty) {
      problem $"writes NodeWarden secrets into ($name), plain text on disk($note)" "read them through fnox exec instead (wrangler dev: CLOUDFLARE_INCLUDE_PROCESS_ENV=true)"
    } else {
      problem $"keeps secrets in ($name) instead of NodeWarden: ($own | str join ', ')($note)" "list them in fnox.toml, store each: mise run vault:set NAME, read them through fnox exec"
    }
  } | compact)
  # Deeper down (a Worker's own folder, an example app, a vendored clone) only a
  # copy of a secret the repo lists counts: the rest are those folders' own local values.
  let nested = (nested-secret-files $d | each {|rel|
    let copied = (env-names ($d | path join $rel) | where {|n| ($n in $listed) and ($n not-in $local) and ($n =~ $SECRETISH) and not ($n =~ $NOT_SECRET) })
    if ($copied | is-empty) { null } else {
      problem $"writes NodeWarden secrets into ($rel), plain text on disk: ($copied | str join ', ')" "read them through fnox exec instead (wrangler dev: CLOUDFLARE_INCLUDE_PROCESS_ENV=true)"
    }
  } | compact)
  $top | append $nested
}

# .env-style files below the repo's top level (up to 3 folders down), build and
# dependency folders skipped.
def nested-secret-files [d: string] {
  let names = ($SECRET_FILES | each {|n| ["-name" $n "-o"] } | flatten | drop 1)
  let r = (do { ^find $d -maxdepth 4 '(' -name node_modules -o -name .git -o -name target -o -name dist -o -name .wrangler -o -name .claude -o -name .src -o -name vendor ')' -prune -o '(' ...$names ')' -type f -print } | complete)
  $r.stdout | lines | each {|p| $p | path relative-to $d } | where {|p| ($p | str contains "/") }
}

def folder-name [nw: record, id: any] { $nw.folders | where id == $id | get -o 0.name | default "No Folder" }

def audit-repo [d: string, gprovs: record, plan: list, nw: any] {
  let f = ($d | path join "fnox.toml")
  if not ($f | path exists) { return (audit-files $d []) }
  let text = (open --raw $f)
  let cfg = (try { $text | from toml } catch { null })
  if $cfg == null { return [(problem "fnox.toml does not parse" "fix the TOML")] }
  let es = (repo-entries $d $gprovs)
  let vault = ($es | where kind in ["vault" "keychain"])
  let own = ($cfg | get -o providers | default {} | columns)
  mut out = []
  if not ($d | path join ".git" | path exists) {
    $out = ($out | append (problem "isn't a git repo, so its fnox.toml is in no repo" "make it one (git init, push), or move its fnox.toml into the repo it belongs to"))
  } else if ($d not-in (extra-repos)) and (do { ^git -C $d ls-files --error-unmatch fnox.toml } | complete).exit_code != 0 {
    # (An extra repo is someone else's: its fnox.toml stays a local file there.)
    $out = ($out | append (problem "fnox.toml isn't committed (git ignores it, or it was never added), so a fresh clone doesn't know its secrets" "commit it: it holds names only"))
  }
  for p in ($es | where kind != "keep" | get provider | compact | uniq | where {|p| $p not-in $own }) {
    let g = ($gprovs | get -o $p)
    $out = ($out | append (if $g == null {
      problem $"uses provider \"($p)\", which nothing defines" $"define [providers.($p)] in fnox.toml"
    } else {
      problem $"\"($p)\" \(folder \"($g.folder? | default $g.type?)\"\) is defined only in this Mac's global fnox config" $"define [providers.($p)] in fnox.toml itself"
    }))
  }
  for e in ($es | where kind == "keychain") {
    $out = ($out | append (problem $"($e.key) still comes from the macOS keychain, not NodeWarden" "mise run vault:preview, then vault:setup"))
  }
  if ($vault | is-not-empty) and ($text =~ '(?m)^\s*#.*(-p keychain|(macOS|OS) keychain)') {
    $out = ($out | append (problem "its comments still say the secrets live in the keychain" "replace them with the standard header: the folders, and mise run vault:set NAME"))
  }
  let writers = (keychain-writers $d)
  if ($writers | is-not-empty) {
    $out = ($out | append (problem $"saves secrets to the macOS keychain instead of NodeWarden, in: ($writers | str join ', ')" "have it run mise run vault:set NAME (nodewarden repo) instead"))
  }
  let passed = (login-passed $cfg)
  if ($passed | is-not-empty) {
    $out = ($out | append (problem $"hands the vault's own login to every command fnox exec runs: ($passed | str join ', ')" "add env = false to each one's line in fnox.toml"))
  }
  if ($vault | is-not-empty) and not (reads-fnox $d) {
    $out = ($out | append (problem "lists secrets, but nothing in the repo reads them through fnox" "run the tasks that need them through fnox exec"))
  }
  if $nw != null {
    for item in ($vault | get item | uniq) {
      let want = (folder-of $plan $item)
      let found = ($nw.items | where name == $item | each {|i| folder-name $nw $i.folderId })
      if ($found | is-empty) {
        $out = ($out | append (problem $"($item) is not in NodeWarden" $"mise run vault:set ($item)"))
      } else if $want not-in $found {
        $out = ($out | append (problem $"($item) is in \"($found | str join ', ')\" but is read from \"($want)\"" $"move it to \"($want)\""))
      }
    }
  }
  $out | append (audit-files $d ($es | get key))
}

def audit-global [] {
  let g = (try { open (global-config) } catch { {} })
  let provs = ($g | get -o providers | default {} | columns | where {|p| $p != "keychain" })
  let secrets = ($g | get -o secrets | default {} | columns | where {|k| $k not-in $KEEP_IN_KEYCHAIN })
  ($provs | each {|p| problem $"says where \"($p)\" secrets live; that belongs in each project's fnox.toml" "mise run vault:standardize --apply (keeps a backup)" })
  | append ($secrets | each {|k| problem $"lists the secret ($k); each project lists its own" "remove it here" })
  | append (login-passed $g | each {|k| problem $"hands ($k), the vault's own login, to every command fnox exec runs" "add env = false to its line (mise run vault:standardize --apply does it)" })
}

# Secrets in NodeWarden's project folders that no repo lists (website logins aside).
def audit-unused [plan: list, nw: record] {
  let used = ($plan | get item)
  $nw.items | where {|i| ($i | get -o login.uris | default [] | is-empty) and ($i.name not-in $used) }
  | each {|i| {name: $i.name, folder: (folder-name $nw $i.folderId)} }
  | where {|r| $r.folder in [$SHARED $UNUSED $REMY_DEV] or ($r.folder starts-with $"($PROJECTS)/") }
}

# ── Standard fnox.toml: header and its own providers ─────────────────────────

const STD_START = "# ── NodeWarden: written by `mise run vault:standardize` (nodewarden repo) ──"
const STD_END = "# ──────────────────────────────────────────────────────────────────────────"

def shared-block [] {
  [
    "[providers.shared]"
    $"# Secrets several projects use: the \"($SHARED)\" folder in NodeWarden."
    'type    = "bitwarden"'
    $"profile = \"($PROFILE)\""
    $"folder  = \"($SHARED)\""
    ""
  ]
}

def std-header [repo: string, uses: list, folder: string] {
  [$STD_START $"# ($repo)'s secrets live in NodeWarden, the joeblew999 vault; only their names are here."]
  | append (if "shared" in $uses { [$"#   provider \"shared\"  = folder \"($SHARED)\"  \(secrets several projects use\)"] } else { [] })
  | append (if "project" in $uses { [$"#   provider \"project\" = folder \"($folder)\"  \(this project's own\)"] } else { [] })
  | append ["# Add or change a value: mise run vault:set NAME   (in the nodewarden repo)"
            "# Commands that need them get them through fnox: fnox exec -- <command>"
            $STD_END ""]
}

# Inserts block before a project's first provider/secrets section, above the
# comment paragraph that introduces it (unless that paragraph is the file's header).
def insert-before-sections [lines: list, block: list] {
  let first = ($lines | enumerate | where {|r| $r.item =~ '^\s*\[(providers\.|secrets\]|profiles\.)' } | get -o 0.index)
  if $first == null { return ($lines | append "" | append $block) }
  let above = ($lines | first $first | reverse | take while {|l| $l =~ '^\s*#' } | length)
  let at = if $above > 0 and $above < $first { $first - $above } else { $first }
  $lines | take $at | append $block | append ($lines | skip $at)
}

# The fnox.toml text as the rule wants it: the standard header at the top and
# [providers.shared] defined in the file. Changes no secret and no other text.
def standardize-text [d: string, text: string, gprovs: record] {
  let cfg = (try { $text | from toml } catch { return $text })
  let uses = (cfg-entries ($d | path basename) $cfg $gprovs | where kind != "keep" | get provider | compact | uniq | where {|p| $p in ["shared" "project"] })
  if ($uses | is-empty) { return $text }
  mut lines = ($text | lines)
  let s = ($lines | enumerate | where item == $STD_START | get -o 0.index)
  if $s != null {
    let e = ($lines | enumerate | skip ($s + 1) | where item == $STD_END | get -o 0.index)
    if $e != null { $lines = ($lines | take $s | append ($lines | skip ($e + 1) | skip while {|l| $l | str trim | is-empty })) }
  }
  if ("shared" in $uses) and ("shared" not-in ($cfg | get -o providers | default {} | columns)) {
    $lines = (insert-before-sections $lines (shared-block))
  }
  ((std-header ($d | path basename) $uses (project-folder ($d | path basename))) | append $lines | str join "\n") + "\n"
}

def show-diff [c: record] {
  let tmp = (mktemp -d)
  $c.old | save -f ($tmp | path join "before")
  $c.new | save -f ($tmp | path join "after")
  print $"── (short $c.path)"
  print (^diff -U1 ($tmp | path join "before") ($tmp | path join "after") | complete | get stdout | lines | skip 2 | str join "\n")
  rm -rf $tmp
}

# ── Commands ─────────────────────────────────────────────────────────────────

def main [] { print "Use the mise tasks: mise tasks | grep vault:" }

# Where every secret the projects use goes in NodeWarden (names only).
def "main plan" [] {
  let plan = (make-plan)
  for g in ($plan | group-by folder | transpose folder rows) {
    print $"($g.folder)  \(($g.rows | length)\)"
    for r in $g.rows { print $"    ($r.item)  ← ($r.repos | str join ', ')" }
  }
  let other = (entries | where kind in ["keep" "other"])
  if ($other | is-not-empty) {
    print "Not in NodeWarden (on purpose):"
    for e in $other { print $"    ($e.item)  \(($e.repo): (if $e.kind == 'keep' { 'stays in the keychain' } else { 'another secret store' })\)" }
  }
}

# How setup will change every fnox.toml, shown as a diff. Changes nothing.
def "main preview" [] {
  let changes = (planned-changes (make-plan))
  for c in $changes { show-diff $c }
  if ($changes | is-empty) { print "Nothing to change: every project already reads from NodeWarden." }
}

# The one-time move from bitwarden.com into NodeWarden, then the switch-over.
def "main setup" [] {
  let plan = (make-plan)
  let src_dir = (source-dir)
  let dst_dir = (target-dir)
  print $"── 1/6 ($plan | length) secrets are listed by your projects \(mise run vault:plan shows where each goes\)"

  print "── 2/6 Sign in"
  let dst = (preset-session $dst_dir "NodeWarden" ($env.VAULT_TARGET_SESSION? | default ""))
  print "  ✓ NodeWarden unlocked"
  let src_st = (status-of $src_dir "")
  let have_src = ($src_st.status != "unauthenticated") and not (same-url $src_st.serverUrl $env.NODEWARDEN_URL)
  let src = if $have_src { preset-session $src_dir "bitwarden.com (the old vault)" ($env.VAULT_SOURCE_SESSION? | default "") } else { "" }
  if $have_src { print "  ✓ bitwarden.com unlocked (read only: nothing there is changed)" } else { print "  - bitwarden.com: not signed in on this Mac; nothing to copy from it" }

  print "── 3/6 Copy into NodeWarden"
  bwx $dst_dir $dst sync | ignore
  let src_items = if $have_src { bwx $src_dir $src sync | ignore; items-of $src_dir $src } else { [] }
  let src_folders = if $have_src { bwx $src_dir $src list folders | from json | where id != null | select id name } else { [] }
  let personal = ($src_items | where organizationId == null)
  let org_count = (($src_items | length) - ($personal | length))
  let old_id = ($src_folders | where name == $OLD_FOLDER | get -o 0.id)
  # A secret the projects use is taken once: from fnox-secrets if it is there, else from wherever it is.
  let chosen = ($plan | each {|r|
    let c = ($personal | where name == $r.item)
    let pick = ($c | where folderId == $old_id | append ($c | where folderId != $old_id) | get -o 0.id)
    if $pick == null { null } else { {id: $pick, folder: $r.folder} }
  } | compact)
  let placed = ($personal | where name not-in $KEEP_IN_KEYCHAIN | each {|si|
    let from = ($src_folders | where id == $si.folderId | get -o 0.name)
    let pick = ($chosen | where id == $si.id | get -o 0.folder)
    let folder = if $pick != null { $pick } else if $from == $OLD_FOLDER { $UNUSED } else { $from }
    {item: $si, folder: $folder}
  })
  let folders = (ensure-folders $dst_dir $dst ($placed | get -o folder | default [] | append ($plan | get folder) | append [$SHARED $REMY_DEV $REMY_SOCIAL]))
  let dst_items = (items-of $dst_dir $dst)
  let existing = ($dst_items | each {|i| $"($i.folderId)|($i.name)|($i.type)" })
  # names vault:rename gave a new name to: never copied again under the old one
  let adopted = ($dst_items | each {|i| $i.fields? | default [] | where name == "renamed_from" | get -o value } | flatten | compact)
  let drop_cols = [id organizationId collectionIds folderId revisionDate creationDate deletedDate object attachments passwordHistory]
  mut have = $existing
  mut created = 0
  mut skipped = 0
  mut failed = []
  mut passkeys = []
  mut attachments = []
  for p in $placed {
    let si = $p.item
    let fid = (folder-id $folders $p.folder)
    let key = $"($fid)|($si.name)|($si.type)"
    if $key in $have or $si.name in $adopted { $skipped += 1; continue }
    let clean = ($si | reject ...($drop_cols | where {|c| $c in ($si | columns) }) | insert folderId $fid)
    let clean = if (is-record ($clean | get -o login)) {
      $clean | update login ($clean.login | reject ...([fido2Credentials passwordRevisionDate] | where {|c| $c in ($clean.login | columns) }))
    } else { $clean }
    let r = ($clean | to json -r | encode base64 | bwx-in $dst_dir $dst create item)
    if $r.exit_code != 0 { $failed = ($failed | append {name: $si.name, why: ($r.stderr | str trim | lines | first)}); continue }
    $created += 1
    $have = ($have | append $key)
    if ($si | get -o login.fido2Credentials | default [] | is-not-empty) { $passkeys = ($passkeys | append $si.name) }
    if ($si | get -o attachments | default [] | is-not-empty) { $attachments = ($attachments | append $si.name) }
    if ($created mod 25) == 0 { print $"    … ($created) copied" }
  }
  print $"  ✓ ($created) items copied, ($skipped) already there"

  # Secrets the projects use that were only in the macOS keychain.
  let now = (items-of $dst_dir $dst | select name folderId)
  let absent = ($plan | where {|r| $now | where name == $r.item and folderId == (folder-id $folders $r.folder) | is-empty })
  let from_kc = (keychain-values ($absent | get item))
  for k in $from_kc {
    let fid = (folder-id $folders (folder-of $plan $k.item))
    let r = (login-item $k.item $k.value $fid | to json -r | encode base64 | bwx-in $dst_dir $dst create item)
    if $r.exit_code != 0 { $failed = ($failed | append {name: $k.item, why: ($r.stderr | str trim | lines | first)}) } else { $created += 1 }
  }
  if ($from_kc | is-not-empty) { print $"  ✓ ($from_kc | length) more copied from the macOS keychain" }

  # Items that exist but hold no value: an older tool left logins with an empty
  # password and fields fnox_service / fnox_account pointing at the keychain.
  let after = (items-of $dst_dir $dst)
  let empty = ($plan | each {|r|
    let hit = ($after | where name == $r.item and folderId == (folder-id $folders $r.folder))
    if ($hit | length) == 1 and ($hit.0.type? == 1) and ($hit.0 | get -o login.password | is-empty) {
      let f = ($hit.0.fields? | default [])
      $r | insert si $hit.0
         | insert service ($f | where name == "fnox_service" | get -o 0.value | default (keychain-service))
         | insert account ($f | where name == "fnox_account" | get -o 0.value | default $r.item)
    } else { null }
  } | compact)
  let filled = (keychain-lookup ($empty | select -o item service account))
  for k in $filled {
    let si = ($empty | where item == $k.item | get 0.si)
    let r = ($si | upsert login ($si.login | upsert password $k.value) | to json -r | encode base64 | bwx-in $dst_dir $dst edit item $si.id)
    if $r.exit_code != 0 { $failed = ($failed | append {name: $k.item, why: ($r.stderr | str trim | lines | first)}) }
  }
  if ($filled | is-not-empty) { print $"  ✓ ($filled | length) empty items filled in from the macOS keychain" }

  # Not copied because the copy failed is reported as failed, not as missing.
  let missing = ($absent | where item not-in ($from_kc | get -o item | default []) | where item not-in ($personal | get -o name | default [])
    | append ($empty | where item not-in ($filled | get -o item | default []) | reject si service account))

  print "── 4/6 Switch every project to NodeWarden"
  let stamp = (date now | format date "%Y-%m-%d-%H%M%S")
  let backup = (fnox-dir | path join "backups" $stamp)
  mkdir $backup
  for c in (planned-changes $plan) {
    let name = if $c.path == (global-config) { "global-config.toml" } else { $"($c.path | path dirname | path basename).fnox.toml" }
    $c.old | save -f ($backup | path join $name)
    $c.new | save -f $c.path
    print $"    ✓ (short $c.path)"
  }
  $dst | ^fnox set --global -p keychain BW_SESSION | ignore
  do -i { ^fnox daemon clear } | complete | ignore
  print $"  ✓ NodeWarden session kept in the keychain; old files saved in (short $backup)"

  print "── 5/6 Check every project"
  let res = (check-all null)
  print-check $res

  print "── 6/6 Finish"
  if $have_src and ($failed | is-empty) {
    with-env {BITWARDENCLI_APPDATA_DIR: $src_dir} { ^bw logout | complete | ignore }
    print "  ✓ the command line is signed out of bitwarden.com (your account and items there are untouched)"
  }
  print ""
  print "Summary"
  print $"  copied: ($created)   already there: ($skipped)   failed: ($failed | length)"
  if $org_count > 0 { print $"  ! ($org_count) items in bitwarden.com shared organizations were not copied \(NodeWarden has no organizations\)" }
  for f in $failed { print $"  ✗ ($f.name): ($f.why)" }
  if ($passkeys | is-not-empty) { print $"  ! passkeys can't be copied; add them again on these sites: ($passkeys | str join ', ')" }
  if ($attachments | is-not-empty) { print $"  ! file attachments were not copied: ($attachments | str join ', ')" }
  if ($missing | is-not-empty) {
    print "  ! these secrets exist nowhere yet (not in bitwarden.com, not in the keychain). Add each once:"
    for m in $missing { print $"      mise run vault:set ($m.item)      \(used by ($m.repos | str join ', ')\)" }
  }
  if ($failed | is-not-empty) { exit 1 }
}

# Unlock NodeWarden for the command line and fnox (session kept in the keychain).
def "main unlock" [] {
  # First time on this Mac (or its fnox config still points at bitwarden.com):
  # set up the global fnox config to read from NodeWarden. Project fnox.toml
  # files come with each repo.
  let g = (global-config)
  let before = (if ($g | path exists) { open --raw $g } else { "" })
  let after = (ensure-global $before)
  if $after != $before {
    mkdir ($g | path dirname)
    if $before != "" { $before | save -f $"($g).backup-(date now | format date '%Y-%m-%d-%H%M%S')" }
    $after | save -f $g
    print $"  ✓ fnox on this Mac reads from NodeWarden \((short $g)(if $before != '' { ', old one backed up' } else { '' })\)"
  }
  let s = (preset-session (target-dir) "NodeWarden" ($env.VAULT_TARGET_SESSION? | default ""))
  $s | ^fnox set --global -p keychain BW_SESSION | ignore
  do -i { ^fnox daemon clear } | complete | ignore
  print "  ✓ NodeWarden unlocked; session kept in the keychain until mise run vault:lock"
}

def "main lock" [] {
  with-env {BITWARDENCLI_APPDATA_DIR: (target-dir)} { ^bw lock | complete | ignore }
  do -i { ^fnox daemon clear } | complete | ignore
  print "  ✓ NodeWarden locked; nothing can read secrets until mise run vault:unlock"
}

def "main status" [] {
  let st = (status-of (target-dir) (keychain-session))
  print $"  server:   ($st | get -o serverUrl | default 'not set yet')"
  print $"  account:  ($st | get -o userEmail | default 'not signed in')"
  print $"  state:    ($st.status)"
  print $"  projects: (if (switched) { 'read from NodeWarden' } else { 'still read from bitwarden.com (run mise run vault:setup)' })"
}

# Folders and item names in NodeWarden, never values.
def "main list" [] {
  let s = (session-or-fail)
  let folders = (bwx (target-dir) $s list folders | from json)
  let items = (items-of (target-dir) $s)
  for f in ($folders | sort-by name) {
    let names = ($items | where folderId == $f.id | get name | sort)
    print $"($f.name)  \(($names | length)\)"
    for n in $names { print $"    ($n)" }
  }
}

# Store or replace one secret in its project's folder. Asks for the value, hidden
# (or takes it from VAULT_VALUE when another task supplies it).
def "main set" [name: string, --folder: string] {
  let s = (session-or-fail)
  let dir = (target-dir)
  let folder = if $folder != null { $folder } else { folder-of (make-plan) $name }
  if $folder == null { error make {msg: $"($name) is not listed in any project's fnox.toml. List it there first, or pass --folder."} }
  let folders = (ensure-folders $dir $s [$folder])
  let fid = (folder-id $folders $folder)
  let value = if ($env.VAULT_VALUE? | is-not-empty) { $env.VAULT_VALUE } else {
    let v = (input -s $"Value for ($name) \(goes in \"($folder)\"\): ")
    print ""
    $v
  }
  if ($value | is-empty) { error make {msg: "empty value: nothing stored"} }
  let found = (items-of $dir $s --folderid $fid | where name == $name)
  let r = if ($found | is-empty) {
    login-item $name $value $fid | to json -r | encode base64 | bwx-in $dir $s create item
  } else {
    let si = ($found | first)
    let login = ($si | get -o login | default {username: null, totp: null, uris: []})
    $si | upsert login ($login | upsert password $value) | to json -r | encode base64 | bwx-in $dir $s edit item $si.id
  }
  if $r.exit_code != 0 { error make {msg: $"($name) not stored: ($r.stderr | str trim)"} }
  do -i { ^fnox daemon clear } | complete | ignore
  print $"  ✓ ($name) stored in NodeWarden \"($folder)\""
}

# Gives an item a new name (a secret saved under an older name than the one a
# project now asks for) and moves it into the folder the projects expect.
# With the same name twice it only moves the item there. One no project lists
# goes to Unused (how a secret a project dropped is retired).
# Values are never read out or printed. Undo: rename it back.
def "main rename" [old: string, new: string] {
  let s = (session-or-fail)
  let dir = (target-dir)
  bwx $dir $s sync | ignore
  let items = (items-of $dir $s)
  let hits = ($items | where name == $old)
  let marker = {name: "renamed_from", value: $old, type: 0}
  if ($hits | is-empty) {
    # Already renamed: make sure the old name is noted, so vault:setup never copies it again.
    let done = ($items | where name == $new)
    if ($done | length) != 1 { error make {msg: $"no item named ($old) in NodeWarden \(and ($done | length) named ($new)\)"} }
    let f = ($done.0.fields? | default [])
    if ($f | where name == "renamed_from" and value == $old | is-not-empty) { print $"  ✓ ($old) → ($new) already done"; return }
    let r = ($done.0 | upsert fields ($f | append $marker) | to json -r | encode base64 | bwx-in $dir $s edit item $done.0.id)
    if $r.exit_code != 0 { error make {msg: $"could not note the old name on ($new): ($r.stderr | str trim)"} }
    print $"  ✓ ($old) → ($new) already done; old name noted"
    return
  }
  if ($hits | length) != 1 { error make {msg: $"expected exactly one item named ($old) in NodeWarden, found ($hits | length)"} }
  let taken = ($items | where name == $new | where {|i| $old != $new })
  if ($taken | is-not-empty) {
    let empty = (($taken | length) == 1) and ($taken.0.type? == 1) and ($taken.0 | get -o login.password | is-empty)
    if not $empty { error make {msg: $"an item named ($new) already exists with a value; nothing changed"} }
    # an empty placeholder under the new name: remove it so the real one takes its place
    let d = (bwx-in $dir $s delete item $taken.0.id)
    if $d.exit_code != 0 { error make {msg: $"could not remove the empty ($new) placeholder: ($d.stderr | str trim)"} }
  }
  # No project lists it: it goes where such secrets wait, Unused.
  let folder = (folder-of (make-plan) $new | default $UNUSED)
  let fid = (folder-id (ensure-folders $dir $s [$folder]) $folder)
  let fields = if $old == $new { $hits.0.fields? | default [] } else { $hits.0.fields? | default [] | append $marker }
  let r = ($hits.0 | upsert name $new | upsert folderId $fid | upsert fields $fields | to json -r | encode base64 | bwx-in $dir $s edit item $hits.0.id)
  if $r.exit_code != 0 { error make {msg: $"($old) not renamed: ($r.stderr | str trim)"} }
  do -i { ^fnox daemon clear } | complete | ignore
  print $"  ✓ (if $old == $new { $old } else { $"($old) → ($new)" }) in \"($folder)\""
}

# Brings every project's fnox.toml, and this Mac's global fnox config, to the
# standard; shows the change, writes it with --apply (the global one backed up).
def "main standardize" [--apply] {
  let g = (global-config)
  let gprovs = (open $g | get -o providers | default {})
  let gold = (open --raw $g)
  let changes = (project-dirs | each {|d|
    let f = ($d | path join "fnox.toml")
    let old = (open --raw $f)
    {path: $f, old: $old, new: (standardize-text $d $old $gprovs)}
  } | append {path: $g, old: $gold, new: (ensure-global $gold)} | where {|c| $c.old != $c.new })
  if ($changes | is-empty) { print "✓ Every fnox.toml has the standard header and its own providers; the global config holds only this Mac's login."; return }
  # Safety: the result must parse and list exactly the same secrets.
  for c in $changes {
    let a = ($c.old | from toml)
    let b = (try { $c.new | from toml } catch { error make {msg: $"(short $c.path): the standard version would not parse; nothing written"} })
    if ($a | get -o secrets) != ($b | get -o secrets) or ($a | get -o profiles) != ($b | get -o profiles) {
      error make {msg: $"(short $c.path): the standard version would change its secrets; nothing written"}
    }
  }
  if not $apply {
    for c in $changes { show-diff $c }
    print $"($changes | length) fnox.toml files would change. Write them: mise run vault:standardize --apply"
    return
  }
  for c in $changes {
    if $c.path == $g { $c.old | save -f $"($g).backup-(date now | format date '%Y-%m-%d-%H%M%S')" }
    $c.new | save -f $c.path
    print $"  ✓ (short $c.path)(if $c.path == $g { ' (old one backed up)' } else { '' })"
  }
  do -i { ^fnox daemon clear } | complete | ignore
  print $"($changes | length) files written; commit the fnox.toml ones in each repo."
}

def "main audit" [] {
  let gprovs = (try { open (global-config) | get -o providers | default {} } catch { {} })
  let plan = (make-plan)
  let nw = (nodewarden-index)
  let results = (all-repos | each {|d|
    let repo = ($d | path basename)
    if $repo in $RETIRED { return {repo: $repo, state: "retired", problems: []} }
    let probs = (audit-repo $d $gprovs $plan $nw)
    let state = if ($probs | is-not-empty) { "fix" } else if ($d | path join "fnox.toml" | path exists) { "ok" } else { "none" }
    {repo: $repo, state: $state, problems: $probs}
  })
  let extras = (extra-repos | each {|d| short $d })
  print $"Every repo in (short (projects-root))(if ($extras | is-empty) { '' } else { ' and ' + ($extras | str join ', ') + ' (VAULT_EXTRA_REPOS)' }), against the rule: its secrets are listed in its"
  print "fnox.toml, which itself says which NodeWarden folders they come from; they live in"
  print "NodeWarden; the repo reads them through fnox; no .env or .dev.vars file holds secrets."
  print ""
  let fix = ($results | where state == "fix")
  for r in $fix {
    print $"✗ ($r.repo)"
    for p in $r.problems { print $"    - ($p.what)"; print $"        fix: ($p.fix)" }
  }
  let ok = ($results | where state == "ok" | get repo)
  print $"✓ ($ok | length) follow the rule(if ($ok | is-empty) { '' } else { ': ' + ($ok | str join ', ') })"
  print $"✓ ($results | where state == 'none' | length) need no secrets"
  let ret = ($results | where state == "retired" | get repo)
  if ($ret | is-not-empty) { print $"– skipped, retired: ($ret | str join ', ')" }
  print ""
  let gp = (audit-global)
  if ($gp | is-empty) {
    print "✓ This Mac's global fnox config holds only how this Mac gets into NodeWarden"
  } else {
    print $"✗ This Mac's global fnox config \((short (global-config))\)"
    for p in $gp { print $"    - ($p.what)"; print $"        fix: ($p.fix)" }
  }
  let unused = if $nw == null { [] } else { audit-unused $plan $nw }
  if $nw == null {
    print "! NodeWarden is locked, so what it holds wasn't checked: mise run vault:unlock"
  } else if ($unused | is-empty) {
    print "✓ NodeWarden holds no project secret that no repo lists"
  } else {
    print $"✗ NodeWarden: ($unused | length) secrets that no repo lists"
    for g in ($unused | group-by folder | transpose folder rows) {
      let old = ($g.folder | str replace $"($PROJECTS)/" "") in $RETIRED
      print $"    - ($g.folder): ($g.rows | length)(if $old { ', a retired project' } else { '' })"
    }
    print "        names: mise run vault:list"
  }
  print ""
  let n = ($fix | length)
  if $n == 0 and ($gp | is-empty) and ($unused | is-empty) and $nw != null {
    print "All good: everything follows the rule."
  } else {
    print $"Left to fix: ($n) repos(if ($gp | is-empty) { '' } else { ', the global fnox config' })(if ($unused | is-empty) { '' } else { $', ($unused | length) unused secrets' })."
    exit 1
  }
}

# The machine-wide `mise run vault:set NAME`: a mise file task in this Mac's mise
# config that hands over to this repo's vault:set, so any repo (and its scripts)
# can store a secret in NodeWarden. fnox can't: its Bitwarden provider only reads.
def "main install-global" [] {
  let dir = ($env.MISE_CONFIG_DIR? | default ($env.HOME | path join ".config/mise") | path join "tasks/vault")
  let f = ($dir | path join "set")
  let root = ($env.FILE_PWD | path dirname)
  let text = ([
    "#!/bin/sh"
    "#MISE description=\"Store or replace one secret in NodeWarden, the joeblew999 vault, in the folder of the project(s) that list it. Asks for the value, hidden (a script can pass it in VAULT_VALUE). Works in every repo: hands over to the nodewarden repo's vault:set. Installed by its mise run setup.\""
    "#MISE raw=true"
    "#USAGE arg \"<name>\" help=\"Secret name, as listed in a project's fnox.toml\""
    "#USAGE flag \"--folder <folder>\" help=\"NodeWarden folder (only for a name no project lists)\""
    $"exec mise -C '($root)' run vault:set \"$usage_name\" ${usage_folder:+--folder \"$usage_folder\"}"
  ] | str join "\n") + "\n"
  if ($f | path exists) and (open --raw $f) == $text { print $"  ✓ mise run vault:set works in every repo \((short $f)\)"; return }
  mkdir $dir
  $text | save -f $f
  ^chmod +x $f
  print $"  ✓ mise run vault:set now works in every repo \((short $f)\)"
}

def "main check" [project?: string] {
  let res = (check-all $project)
  print-check $res
  if ($res | any {|r| $r.failed | is-not-empty }) { exit 1 }
}
