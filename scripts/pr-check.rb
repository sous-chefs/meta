# frozen_string_literal: true

require 'json'
require 'open3'

# One Swamp iteration per reviewed head. Only GitHub decides the aggregate
# state, including on cookbooks whose check matrix spans several pages.
class PrCheck
  QUERY = <<~GRAPHQL
    query($repo: String!, $number: Int!) {
      repository(owner: "sous-chefs", name: $repo) {
        pullRequest(number: $number) {
          state headRefOid isDraft title baseRefName
          commits(last: 1) {
            nodes { commit { oid statusCheckRollup {
              state contexts { totalCount checkRunCountsByState { state count } }
            } } }
          }
        }
      }
    }
  GRAPHQL

  def initialize(ref)
    match = /\A([A-Za-z0-9_.-]+)#([1-9]\d*)@([0-9a-f]{40})\z/.match(ref)
    raise ArgumentError, 'Expected cookbook#number@full-head-sha' unless match

    @repo, @number, @sha = match.captures
    @url = "https://github.com/sous-chefs/#{@repo}/pull/#{@number}"
  end

  def snapshot
    json, status = Open3.capture2('gh', 'api', 'graphql', '-f', "query=#{QUERY}",
                                '-f', "repo=#{@repo}", '-F', "number=#{@number}")
    raise 'Cannot read GitHub checks' unless status.success?

    JSON.parse(json).fetch('data').fetch('repository').fetch('pullRequest')
  end

  def classify(pr)
    return 'head-changed' unless pr.fetch('headRefOid') == @sha
    return pr.fetch('state').downcase unless pr.fetch('state') == 'OPEN'
    return 'excluded' if pr.fetch('isDraft') || pr.fetch('baseRefName') != 'main' ||
                         pr.fetch('title').match?(/\Achore(?:\([^)]+\))?!?: release\b/i)

    commit = pr.fetch('commits').fetch('nodes').last.fetch('commit')
    return 'head-changed' unless commit.fetch('oid') == @sha

    rollup = commit.fetch('statusCheckRollup')
    return 'pending' unless rollup && rollup.fetch('contexts').fetch('totalCount').positive?

    case rollup.fetch('state')
    when 'FAILURE', 'ERROR' then 'failed'
    when 'SUCCESS'
      counts = rollup.fetch('contexts').fetch('checkRunCountsByState')
      counts.any? { |c| c['state'] == 'SUCCESS' && c['count'].positive? } ? 'passed' : 'pending'
    else 'pending'
    end
  end

  # Auxiliary checks can finish before the integration matrix is created.
  def ci_run
    url = "repos/sous-chefs/#{@repo}/actions/workflows/ci.yml/runs?event=pull_request&head_sha=#{@sha}&per_page=1"
    json, status = Open3.capture2('gh', 'api', url)
    raise 'Cannot read the cookbook CI workflow' unless status.success?

    JSON.parse(json).fetch('workflow_runs').first
  end

  def wait(seconds)
    events = %w[check_suite.status.changed head.changed state.changed]
    types = events.map { |event| "com.github.pull_request.#{event}.v1" }.join(',')
    _, status = Open3.capture2('gh', 'event', 'listen', '--resource', @url,
                               '--event', types, '--timeout', "#{seconds}s")
    raise 'Cannot subscribe to GitHub events' unless [0, 8].include?(status.exitstatus)

    status.exitstatus == 8 ? :timeout : :event
  end

  def report(seconds: 300)
    deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + seconds
    loop do
      pr = snapshot
      state = classify(pr)
      if state == 'passed'
        run = ci_run
        state = if !run || run['status'] != 'completed'
                  'pending'
                elsif run['conclusion'] == 'success'
                  'passed'
                else
                  'failed'
                end
      end
      remaining = (deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)).ceil
      unless state == 'pending' && remaining.positive?
        checks = pr.dig('commits', 'nodes', 0, 'commit', 'statusCheckRollup', 'contexts', 'totalCount')
        return { url: @url, reviewed: @sha, state: state, checks: checks }
      end

      # A timeout also wakes us to reconcile an event missed during subscription.
      deadline = 0 if wait(remaining) == :timeout
    end
  end
end

if $PROGRAM_NAME == __FILE__
  check = PrCheck.new(ENV['REVIEWED_PR'] || ARGV.fetch(0))
  puts JSON.generate(check.report)
end
