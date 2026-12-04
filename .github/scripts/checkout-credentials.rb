#!/usr/bin/env ruby
# checkout-credentials.rb: no workflow in this repo leaves the job token where the
# caller's build can read it (ledger #1725). rust.yml compiles every caller's lock, so
# every build script and proc macro of 50-odd repos runs in its jobs.
#
#   CHECKOUT     every actions/checkout says `persist-credentials: false` (the default
#                writes the token into .git/config for the rest of the job).
#   PERMISSIONS  the workflow declares top-level `permissions`, and it and every job's
#                own grant at most `contents: read`. Undeclared means the caller's
#                default, which can be write-all. One named exception: publisher?.
#
# Ruby because its YAML parser ships with it, on the runner and on macOS alike.
# Run: ruby .github/scripts/checkout-credentials.rb [workflow.yml ...]   (exit 0 = clean)
require "yaml"

ALLOWED = { "contents" => "read" }.freeze

# The ONE exception (ledger #4744): attaching built archives to a release needs these grants,
# exactly. Two kinds of job may hold them, and only these, while they run no repository code:
#   - release-binaries.yml's `publish` job, which has no actions/checkout step (checked below),
#     so no caller build ever sees the token;
#   - a job that CALLS release-binaries.yml (`uses:`), which GitHub requires to grant what the
#     called jobs ask for. Such a job has no steps of its own; the called workflow's own jobs are
#     held to the rule above (`build` reads, `publish` checks out nothing).
PUBLISHER_GRANTS = {
  "contents" => "write", "id-token" => "write", "attestations" => "write"
}.freeze

def publisher?(name, jid, job)
  (name == "release-binaries.yml" && jid == "publish") ||
    job["uses"].to_s.match?(%r{/\.github/workflows/release-binaries\.yml(@|\z)})
end

def narrow?(perms)
  return false unless perms.is_a?(Hash)
  perms.all? { |k, v| v == "none" || ALLOWED[k] == v }
end

files = ARGV.empty? ? Dir[File.join(__dir__, "..", "workflows", "*.yml")].sort : ARGV
abort "no workflows found: the check would pass on nothing" if files.empty?

findings = []
checkouts = 0
files.each do |path|
  name = File.basename(path)
  doc = YAML.safe_load(File.read(path), aliases: false) || {}
  if !doc.key?("permissions")
    findings << "#{name}: no top-level permissions (the caller's default applies)"
  elsif !narrow?(doc["permissions"])
    findings << "#{name}: top-level permissions #{doc["permissions"].inspect} grant more than contents: read"
  end
  (doc["jobs"] || {}).each do |jid, job|
    if publisher?(name, jid, job)
      if job["permissions"] != PUBLISHER_GRANTS
        findings << "#{name} job #{jid}: permissions #{job["permissions"].inspect} are not exactly the publisher's #{PUBLISHER_GRANTS.inspect}"
      end
      if (job["steps"] || []).any? { |st| st["uses"].to_s.start_with?("actions/checkout@") }
        findings << "#{name} job #{jid}: a publisher holds write grants, so it must check out nothing"
      end
    elsif job.key?("permissions") && !narrow?(job["permissions"])
      findings << "#{name} job #{jid}: permissions #{job["permissions"].inspect} grant more than contents: read"
    end
    (job["steps"] || []).each do |step|
      next unless step["uses"].to_s.start_with?("actions/checkout@")
      checkouts += 1
      if (step["with"] || {})["persist-credentials"] != false
        findings << "#{name} job #{jid}: actions/checkout without persist-credentials: false"
      end
    end
  end
end

abort "no actions/checkout found: the check is reading nothing" if checkouts.zero?
if findings.empty?
  puts "#{checkouts} checkouts in #{files.size} workflows: none persists credentials, no grant above contents: read"
else
  findings.each { |f| puts "::error::#{f}" }
  exit 1
end
