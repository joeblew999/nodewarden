#!/usr/bin/env nu
# Run via mise tasks only: edge:status, edge:site (read-only), edge:setup,
# edge:remove-site.
#
# NodeWarden on your own Cloudflare domain. The address (NODEWARDEN_URL) is in
# joeblew999/local.env, never committed, so it stays out of this public repo.
#   - DNS: a proxied record for the host (AAAA 100::, no origin server: the
#     Worker answers). The zone's own *.<domain> certificate covers it, so no
#     certificate names the host and it stays out of the public certificate
#     logs that bots watch for new sites.
#   - A rate limit on the sign-in endpoints (the free plan's one rule), so a
#     flood is stopped at Cloudflare's edge before it runs (and bills) the Worker.
#   - edge:site / edge:remove-site: list / delete everything on Cloudflare that
#     serves a hostname (for retiring an old site on the zone).
#   - The route itself comes from `mise run deploy` (wrangler deploy --routes),
#     which also keeps the old workers.dev address and preview URLs off.
# Reads CLOUDFLARE_API_TOKEN from NodeWarden (Shared) through fnox; never prints it.

$env.FNOX_NON_INTERACTIVE = "1"
const API = "https://api.cloudflare.com/client/v4"
const RULE_REF = "nodewarden_sign_in"
const RULE_LIMIT = 10
const RULE_DESC = "NodeWarden sign-in: at most 10 requests per 10 s per IP"
# Free plan: the expression may only use the path (so it applies zone-wide;
# no other site on the zone serves these paths), counted per IP, 10 s windows.
const RULE_EXPR = '(starts_with(http.request.uri.path, "/identity/")) or (starts_with(http.request.uri.path, "/api/accounts/register")) or (http.request.uri.path eq "/api/accounts/password-hint")'

def fail [msg: string] { print -e $"  ✗ ($msg)"; exit 1 }

def host [] {
  let u = ($env.NODEWARDEN_URL? | default "")
  let p = (try { $u | url parse } catch { null })
  if $p == null or $p.scheme != "https" or ($p.host | str ends-with ".workers.dev") or ($p.path not-in ["" "/"]) {
    fail $"NODEWARDEN_URL must be https://<a host on your own Cloudflare domain> \(joeblew999/local.env; mise run setup writes it\); it is '($u)'"
  }
  $p.host
}

def token [] {
  let r = (do { ^fnox get CLOUDFLARE_API_TOKEN } | complete)
  let t = ($r.stdout | str trim)
  if $r.exit_code != 0 or ($t | is-empty) {
    fail "Can't read CLOUDFLARE_API_TOKEN from NodeWarden. Run mise run vault:unlock, then this again."
  }
  $t
}

# One Cloudflare API call: {status, ok, result, errors}.
def cf [t: string, method: string, path: string, body?: any] {
  let url = $"($API)($path)"
  let h = [Authorization $"Bearer ($t)"]
  let r = (try {
    match $method {
      "GET" => (http get --full --allow-errors --max-time 30sec --headers $h $url)
      "POST" => (http post --full --allow-errors --max-time 30sec --headers $h --content-type application/json $url $body)
      "PUT" => (http put --full --allow-errors --max-time 30sec --headers $h --content-type application/json $url $body)
      "DELETE" => (http delete --full --allow-errors --max-time 30sec --headers $h $url)
      "PATCH" => (http patch --full --allow-errors --max-time 30sec --headers $h --content-type application/json $url $body)
    }
  } catch {|e| {status: 0, body: {success: false, errors: [{code: 0, message: $e.msg}]}} })
  let b = (if ($r.body | describe | str starts-with "record") { $r.body } else { try { $r.body | from json } catch { {} } })
  {
    status: $r.status
    ok: ($b.success? == true)
    result: ($b.result? | default null)
    errors: ($b.errors? | default [] | each {|x| $"($x.message? | default '?') \(code ($x.code? | default '?')\)" })
  }
}

# Why a call failed, in plain words. `perm` names the token permission it needs.
def why [r: record, perm: string] {
  if $r.status in [401 403] {
    $"the Cloudflare API token isn't allowed to: ($perm). Add that permission to the token \(dash.cloudflare.com → My Profile → API Tokens\)"
  } else if $r.status == 0 {
    $"no answer from Cloudflare: ($r.errors | str join '; ')"
  } else {
    $"Cloudflare answered HTTP ($r.status): ($r.errors | str join '; ')"
  }
}

# The zone holding the host: its longest suffix that is a zone on this account.
def zone [t: string, h: string] {
  let labels = ($h | split row ".")
  for i in 1..<(($labels | length) - 1) {
    let name = ($labels | skip $i | str join ".")
    let r = (cf $t GET $"/zones?name=($name)")
    if not $r.ok { fail $"Can't look up the zone ($name): (why $r 'Zone → Zone → Read')" }
    if ($r.result | is-not-empty) { return ($r.result | first) }
  }
  fail $"No zone on this Cloudflare account holds ($h)."
}

# The certificate name an address is served under (curl's verbose output), or null.
def served-cert [h: string] {
  let r = (do { ^curl -sv --max-time 15 -o /dev/null $"https://($h)/alive" } | complete)
  $r.stderr | parse --regex 'matched cert.s "(?<name>[^"]+)"' | get -o 0.name
}

def answers [url: string] {
  let r = (try { http get --full --allow-errors --max-time 15sec $url } catch { {status: 0} })
  $r.status
}

def report [t: string, h: string, z: record] {
  let zid = $z.id
  let script = (open wrangler.toml | get name)
  mut bad = 0
  print $"NodeWarden at https://($h) \(zone ($z.name), ($z.plan.name? | default '?') plan\)"

  let dns = (cf $t GET $"/zones/($zid)/dns_records?name=($h)")
  if not $dns.ok {
    print $"  ? DNS: (why $dns 'Zone → DNS → Read')"
  } else if ($dns.result | is-empty) {
    print "  ✗ DNS: no record yet: mise run edge:setup"; $bad += 1
  } else if ($dns.result | all {|x| $x.proxied? == true }) {
    print $"  ✓ DNS: ($dns.result | each {|x| $'($x.type) ($x.content)' } | str join ', '), proxied"
  } else {
    print "  ✗ DNS: a record exists but isn't proxied (orange cloud), so the Worker never sees its traffic"; $bad += 1
  }

  let routes = (cf $t GET $"/zones/($zid)/workers/routes")
  if not $routes.ok {
    print $"  ? route: (why $routes 'Zone → Workers Routes → Read')"
  } else {
    let mine = ($routes.result | where {|x| ($x.pattern | str starts-with $"($h)/") })
    if ($mine | is-empty) {
      print "  ✗ route: none yet: mise run deploy"; $bad += 1
    } else {
      for x in $mine {
        let ok = ($x.script? == $script)
        print $"  (if $ok { '✓' } else { '✗' }) route: ($x.pattern) → ($x.script? | default 'no Worker')"
        if not $ok { $bad += 1 }
      }
    }
  }

  let cert = (served-cert $h)
  if $cert == null {
    print "  – certificate: checked once the address answers"
  } else if $cert == $h {
    print $"  ! certificate: one names ($h), so it is listed in the public certificate logs"
  } else {
    print $"  ✓ certificate: the zone's ($cert) one; none names ($h)"
  }

  let rl = (cf $t GET $"/zones/($zid)/rulesets/phases/http_ratelimit/entrypoint")
  if $rl.status == 404 {
    print "  ✗ rate limit: none yet: mise run edge:setup"; $bad += 1
  } else if not $rl.ok {
    print $"  ? rate limit: (why $rl 'Zone → Zone WAF → Read')"
  } else {
    let rules = ($rl.result.rules? | default [])
    let mine = ($rules | where {|x| $x.ref? == $RULE_REF })
    if ($mine | is-not-empty) {
      let r = $mine.0
      print $"  ✓ rate limit: sign-in endpoints, ($r.ratelimit.requests_per_period) requests per ($r.ratelimit.period) s per IP, then blocked \(($r.enabled? | default true | if $in { 'on' } else { 'OFF' })\)"
    } else {
      print $"  ✗ rate limit: none for NodeWarden yet: mise run edge:setup"; $bad += 1
    }
    for r in ($rules | where {|x| $x.ref? != $RULE_REF }) {
      print $"    also on this zone: ($r.description? | default '(no description)'): ($r.expression), ($r.ratelimit.requests_per_period? | default '?') per ($r.ratelimit.period? | default '?') s per IP \(($r.action)(if ($r.enabled? | default true) { '' } else { ', OFF' })\)"
    }
  }

  let bots = (cf $t GET $"/zones/($zid)/bot_management")
  if not $bots.ok {
    print $"  ? Bot Fight Mode: (why $bots 'Zone → Bot Management → Read')"
  } else if ($bots.result.fight_mode? == true) {
    print "  ✗ Bot Fight Mode is on: it blocks the Bitwarden apps and extension. Turn it off: dashboard → the domain → Security → Bots"; $bad += 1
  } else {
    print "  ✓ Bot Fight Mode off (it would block the Bitwarden apps)"
  }

  let sec = (cf $t GET $"/zones/($zid)/settings/security_level")
  if $sec.ok and ($sec.result.value? == "under_attack") {
    print "  ✗ security level is \"I'm Under Attack\": its browser check blocks the Bitwarden apps"; $bad += 1
  }

  let sub = (cf $t GET $"/accounts/($z.account.id)/workers/scripts/($script)/subdomain")
  let old = ($env.NODEWARDEN_WORKERS_DEV? | default "")
  if not $sub.ok {
    print $"  ? old address ($old): (why $sub 'Account → Workers Scripts → Read')"
  } else if ($sub.result.enabled? == true) or ($sub.result.previews_enabled? == true) {
    let on = ([[($sub.result.enabled? == true) "workers.dev address"] [($sub.result.previews_enabled? == true) "preview URLs"]] | where {|x| $x.0 } | each {|x| $x.1 } | str join " and ")
    print $"  ✗ old address ($old): ($on) still on: mise run deploy turns them off"; $bad += 1
  } else {
    print $"  ✓ old address ($old): off, preview URLs off"
  }

  let code = (answers $"https://($h)/alive")
  if $code == 200 { print $"  ✓ https://($h)/alive answers" } else { print $"  ✗ https://($h)/alive: (if $code == 0 { 'no answer' } else { $'HTTP ($code)' })"; $bad += 1 }
  $bad
}

def "main status" [] {
  let h = (host)
  let t = (token)
  let bad = (report $t $h (zone $t $h))
  if $bad > 0 { exit 1 }
}

def "main setup" [] {
  let h = (host)
  let t = (token)
  let z = (zone $t $h)
  print $"Setting up https://($h) on Cloudflare \(zone ($z.name)\):"

  let dns = (cf $t GET $"/zones/($z.id)/dns_records?name=($h)")
  if not $dns.ok { fail $"DNS: (why $dns 'Zone → DNS → Read')" }
  if ($dns.result | is-empty) {
    let r = (cf $t POST $"/zones/($z.id)/dns_records" {
      type: "AAAA", name: $h, content: "100::", proxied: true, ttl: 1,
      comment: "NodeWarden: answered by the Worker route, no origin server"})
    if not $r.ok { fail $"DNS: (why $r 'Zone → DNS → Edit')" }
    print "  ✓ DNS record added (AAAA 100::, proxied: the Worker answers)"
  } else if ($dns.result | all {|x| $x.proxied? == true }) {
    print "  ✓ DNS record already there, proxied"
  } else {
    fail $"DNS: ($h) already has a record that isn't proxied, so the Worker would never see its traffic. Fix or remove it in the dashboard, then run this again."
  }

  let rule = {
    ref: $RULE_REF, description: $RULE_DESC, expression: $RULE_EXPR, action: "block", enabled: true,
    ratelimit: {characteristics: ["cf.colo.id" "ip.src"], period: 10, requests_per_period: $RULE_LIMIT, mitigation_timeout: 10}
  }
  let ep = (cf $t GET $"/zones/($z.id)/rulesets/phases/http_ratelimit/entrypoint")
  let done = if $ep.status == 404 {
    let r = (cf $t PUT $"/zones/($z.id)/rulesets/phases/http_ratelimit/entrypoint" {rules: [$rule]})
    if not $r.ok { fail $"rate limit: (why $r 'Zone → Zone WAF → Edit')" }
    "added"
  } else if not $ep.ok {
    fail $"rate limit: (why $ep 'Zone → Zone WAF → Read')"
  } else {
    let rules = ($ep.result.rules? | default [])
    let mine = ($rules | where {|x| $x.ref? == $RULE_REF })
    if ($mine | is-not-empty) {
      let r = (cf $t PATCH $"/zones/($z.id)/rulesets/($ep.result.id)/rules/($mine.0.id)" $rule)
      if not $r.ok { fail $"rate limit: (why $r 'Zone → Zone WAF → Edit')" }
      "already there, settings confirmed"
    } else if ($rules | is-not-empty) and ($z.plan.legacy_id? == "free") {
      fail $"rate limit: the free plan allows one rule and this zone already uses it for: ($rules | each {|x| $x.description? | default $x.expression } | str join '; '). Remove that one first \(for an old site: mise run edge:site HOST, then edge:remove-site HOST\), then run this again."
    } else {
      let r = (cf $t POST $"/zones/($z.id)/rulesets/($ep.result.id)/rules" $rule)
      if not $r.ok { fail $"rate limit: (why $r 'Zone → Zone WAF → Edit')" }
      "added"
    }
  }
  print $"  ✓ rate limit on sign-in \(($RULE_LIMIT) requests per 10 s per IP, then blocked 10 s\): ($done)"
  print ""
  let bad = (report $t $h $z)
  print ""
  if $bad > 0 {
    print "Next: mise run deploy (puts NodeWarden on this address and turns the old one off), then mise run edge:status."
  }
}

# Everything on Cloudflare that serves a hostname: DNS records, Worker routes,
# Worker custom domains, zone rules naming it, the Workers behind them, and a
# Cloudflare Tunnel behind it (a CNAME to <id>.cfargotunnel.com).
def site [t: string, h: string] {
  let z = (zone $t $h)
  let acct = $z.account.id
  let dns = (cf $t GET $"/zones/($z.id)/dns_records?name=($h)")
  if not $dns.ok { fail $"DNS: (why $dns 'Zone → DNS → Read')" }
  let routes = (cf $t GET $"/zones/($z.id)/workers/routes")
  if not $routes.ok { fail $"routes: (why $routes 'Zone → Workers Routes → Read')" }
  let domains = (cf $t GET $"/accounts/($acct)/workers/domains?hostname=($h)")
  if not $domains.ok { fail $"custom domains: (why $domains 'Account → Workers Scripts → Read')" }
  mut rules = []
  for phase in [http_ratelimit http_request_firewall_custom] {
    let rs = (cf $t GET $"/zones/($z.id)/rulesets/phases/($phase)/entrypoint")
    if $rs.status == 404 { continue }
    if not $rs.ok { fail $"($phase) rules: (why $rs 'Zone → Zone WAF → Read')" }
    for r in ($rs.result.rules? | default [] | where {|x| ($x.expression? | default '' | str contains $'"($h)"') }) {
      let others = ($r.expression | parse --regex '"(?<n>[a-z0-9-]+(?:\.[a-z0-9-]+)+)"' | get n | where {|n| $n != $h } | uniq)
      $rules = ($rules | append {phase: $phase, ruleset: $rs.result.id, id: $r.id, what: ($r.description? | default $r.expression), others: $others})
    }
  }
  let my_routes = ($routes.result | where {|x| ($x.pattern | str starts-with $"($h)/") or $x.pattern == $h })
  let scripts = ($my_routes | get -o script | append ($domains.result | get -o service) | compact | uniq)
  # a Worker is only deleted when this host is all it serves
  let all_domains = (cf $t GET $"/accounts/($acct)/workers/domains")
  let workers = ($scripts | each {|w|
    let elsewhere = (($routes.result | where {|x| $x.script? == $w and not (($x.pattern | str starts-with $"($h)/") or $x.pattern == $h) } | get pattern)
      | append (if $all_domains.ok { $all_domains.result | where {|x| $x.service? == $w and $x.hostname != $h } | get hostname } else { ["(couldn't list custom domains)"] }))
    {name: $w, elsewhere: $elsewhere}
  })
  let tunnels = ($dns.result | where type == "CNAME" | get content
    | parse --regex '^(?<id>[0-9a-f-]{36})\.cfargotunnel\.com$' | get id | uniq | each {|id|
      let tn = (cf $t GET $"/accounts/($acct)/cfd_tunnel/($id)")
      if not $tn.ok { fail $"tunnel ($id): (why $tn 'Account → Cloudflare Tunnel → Read')" }
      let cfg = (cf $t GET $"/accounts/($acct)/cfd_tunnel/($id)/configurations")
      let users = (cf $t GET $"/zones/($z.id)/dns_records?content=($id).cfargotunnel.com")
      let others = ($cfg.result.config.ingress? | default [] | get -o hostname | compact
        | append ($users.result? | default [] | get name) | where {|n| $n != $h } | uniq)
      {id: $id, name: $tn.result.name, connectors: ($tn.result.connections? | default [] | length), others: $others}
    })
  {zone: $z, dns: $dns.result, routes: $my_routes, domains: $domains.result, rules: $rules, workers: $workers, tunnels: $tunnels}
}

def print-site [s: record, h: string] {
  print $"Everything on Cloudflare for ($h) \(zone ($s.zone.name)\):"
  for d in $s.dns { print $"  DNS record   ($d.type) ($d.content)(if $d.proxied? == true { ', proxied' } else { '' })" }
  for r in $s.routes { print $"  route        ($r.pattern) → ($r.script? | default 'no Worker')" }
  for d in $s.domains { print $"  domain       ($d.hostname) → Worker ($d.service)" }
  for r in $s.rules { print $"  rule         ($r.phase): ($r.what)(if ($r.others | is-empty) { '' } else { $' (also names ($r.others | str join ', '): kept)' })" }
  for w in $s.workers {
    if ($w.elsewhere | is-empty) { print $"  Worker       ($w.name) \(serves only ($h): deleted with it\)" } else { print $"  Worker       ($w.name) \(also serves ($w.elsewhere | str join ', '): kept\)" }
  }
  for n in $s.tunnels {
    let live = (if $n.connectors > 0 { $", ($n.connectors) connector connection\(s\) live" } else { ", no connector running" })
    if ($n.others | is-empty) { print $"  tunnel       ($n.name)($live) \(serves only ($h): deleted with it\)" } else { print $"  tunnel       ($n.name)($live) \(also serves ($n.others | str join ', '): kept\)" }
  }
  if ([$s.dns $s.routes $s.domains $s.rules $s.workers $s.tunnels] | all {|x| $x | is-empty }) { print "  nothing" }
}

def "main site" [h: string] {
  let t = (token)
  print-site (site $t $h) $h
}

def "main remove-site" [h: string] {
  let t = (token)
  if $h == (try { $env.NODEWARDEN_URL | url parse | get host } catch { "" }) { fail $"($h) is NodeWarden's own address." }
  let s = (site $t $h)
  print-site $s $h
  let z = $s.zone
  for r in ($s.rules | where {|x| $x.others | is-empty }) {
    let x = (cf $t DELETE $"/zones/($z.id)/rulesets/($r.ruleset)/rules/($r.id)")
    if not $x.ok { fail $"rule ($r.what): (why $x 'Zone → Zone WAF → Edit')" }
    print $"  ✓ deleted rule: ($r.what)"
  }
  for r in $s.routes {
    let x = (cf $t DELETE $"/zones/($z.id)/workers/routes/($r.id)")
    if not $x.ok { fail $"route ($r.pattern): (why $x 'Zone → Workers Routes → Edit')" }
    print $"  ✓ deleted route: ($r.pattern)"
  }
  for d in $s.domains {
    let x = (cf $t DELETE $"/accounts/($z.account.id)/workers/domains/($d.id)")
    if not $x.ok { fail $"domain ($d.hostname): (why $x 'Account → Workers Scripts → Edit')" }
    print $"  ✓ deleted custom domain: ($d.hostname)"
  }
  # a custom domain takes its own DNS record with it; delete whatever is left
  let left = (cf $t GET $"/zones/($z.id)/dns_records?name=($h)")
  for d in ($left.result? | default []) {
    let x = (cf $t DELETE $"/zones/($z.id)/dns_records/($d.id)")
    if not $x.ok { fail $"DNS record ($d.type) ($d.content): (why $x 'Zone → DNS → Edit')" }
    print $"  ✓ deleted DNS record: ($d.type) ($d.content)"
  }
  for w in ($s.workers | where {|x| $x.elsewhere | is-empty }) {
    let x = (cf $t DELETE $"/accounts/($z.account.id)/workers/scripts/($w.name)?force=true")
    if not $x.ok { fail $"Worker ($w.name): (why $x 'Account → Workers Scripts → Edit')" }
    print $"  ✓ deleted Worker: ($w.name)"
  }
  for n in ($s.tunnels | where {|x| $x.others | is-empty }) {
    # drop the connector connections first: a tunnel with live ones can't be deleted
    let c = (cf $t DELETE $"/accounts/($z.account.id)/cfd_tunnel/($n.id)/connections")
    if not $c.ok and $c.status != 404 { fail $"tunnel ($n.name) connections: (why $c 'Account → Cloudflare Tunnel → Edit')" }
    let x = (cf $t DELETE $"/accounts/($z.account.id)/cfd_tunnel/($n.id)")
    if not $x.ok { fail $"tunnel ($n.name): (why $x 'Account → Cloudflare Tunnel → Edit')" }
    print $"  ✓ deleted tunnel: ($n.name)"
  }
  print $"  ✓ ($h) is gone from Cloudflare"
}

def main [] { print "usage: edge.nu status|setup|site HOST|remove-site HOST (run via the edge:* mise tasks)" }
