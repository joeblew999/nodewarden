#!/usr/bin/env nu
# One-off, run via mise tasks only: cleanup:doors-try:preview (read-only) and
# cleanup:doors-try. Retires the old doors-try experiment everywhere: its apps
# on Fly.io (the doors apps and the tunnel's connector), doors.ubuntusoftware.net
# with its rate-limit rule and Cloudflare Tunnel, and its GitHub repo.
# Remove this file and the two tasks once it has run.

const HOST = "doors.ubuntusoftware.net"
const PREFIX = "doors-try"
const REPO = "joeblew999/doors-try"

def fly-apps [] {
  let r = (do { ^fly apps list --json } | complete)
  if $r.exit_code != 0 { print -e $"  ✗ Fly: ($r.stderr | str trim)"; exit 1 }
  $r.stdout | from json
    | each {|a| {name: ($a.Name? | default $a.name?), status: ($a.Status? | default $a.status? | default "?")} }
    | where {|a| $a.name == $PREFIX or ($a.name | str starts-with $"($PREFIX)-") }
}

def repo-exists [] { (do { ^gh repo view $REPO --json name } | complete).exit_code == 0 }

def "main preview" [] {
  ^nu scripts/edge.nu site $HOST
  print "On Fly.io:"
  let apps = (fly-apps)
  if ($apps | is-empty) { print "  nothing" }
  for a in $apps { print $"  app          ($a.name) \(($a.status)\): destroyed, with its machines and volumes" }
  print "On GitHub:"
  print (if (repo-exists) { $"  repo         ($REPO): deleted for good" } else { "  nothing" })
}

def "main run" [] {
  for a in (fly-apps) {
    let r = (do { ^fly apps destroy $a.name --yes } | complete)
    if $r.exit_code != 0 { print -e $"  ✗ Fly app ($a.name): ($r.stderr | str trim)"; exit 1 }
    print $"  ✓ destroyed Fly app ($a.name)"
  }
  ^nu scripts/edge.nu remove-site $HOST
  if (repo-exists) {
    let r = (do { ^gh repo delete $REPO --yes } | complete)
    if $r.exit_code != 0 { print -e $"  ✗ GitHub repo ($REPO): ($r.stderr | str trim)"; exit 1 }
    print $"  ✓ deleted GitHub repo ($REPO)"
  }
  print "  ✓ doors-try is gone"
}

def main [] { print "usage: cleanup-doors-try.nu preview|run (via mise run cleanup:doors-try:preview / cleanup:doors-try)" }
