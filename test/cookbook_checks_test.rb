# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../scripts/pr-check'

class PrCheckTest < Minitest::Test
  SHA = 'a' * 40

  def setup
    @check = PrCheck.new("nfs#1@#{SHA}")
    @rollup = { 'state' => 'SUCCESS', 'contexts' => {
      'totalCount' => 167, 'checkRunCountsByState' => [{ 'state' => 'SUCCESS', 'count' => 165 }]
    } }
    @commit = { 'oid' => SHA, 'statusCheckRollup' => @rollup }
    @pr = { 'state' => 'OPEN', 'isDraft' => false, 'headRefOid' => SHA,
            'baseRefName' => 'main', 'title' => 'fix: example', 'commits' => { 'nodes' => [{ 'commit' => @commit }] } }
  end

  def test_only_full_reviewed_heads
    assert_raises(ArgumentError) { PrCheck.new('nfs#1@abc') }
    assert_raises(ArgumentError) { PrCheck.new("other/nfs#1@#{SHA}") }
    assert_equal 'head-changed', @check.classify(@pr.merge('headRefOid' => 'b' * 40))
    @commit['oid'] = 'c' * 40
    assert_equal 'head-changed', @check.classify(@pr)
  end

  def test_exclusions
    assert_equal 'excluded', @check.classify(@pr.merge('title' => 'chore(main): release 2.0.0'))
    assert_equal 'excluded', @check.classify(@pr.merge('isDraft' => true))
    assert_equal 'excluded', @check.classify(@pr.merge('baseRefName' => 'other'))
    assert_equal 'merged', @check.classify(@pr.merge('state' => 'MERGED'))
  end

  def test_large_matrix_and_missing_checks
    assert_equal 'passed', @check.classify(@pr)
    @rollup['state'] = 'FAILURE'
    assert_equal 'failed', @check.classify(@pr)
    @rollup['state'] = 'SUCCESS'
    @rollup['contexts']['checkRunCountsByState'] = [{ 'state' => 'SKIPPED', 'count' => 167 }]
    assert_equal 'pending', @check.classify(@pr)
    @commit['statusCheckRollup'] = nil
    assert_equal 'pending', @check.classify(@pr)
  end

  def test_early_green_before_ci
    pr = @pr
    @check.define_singleton_method(:snapshot) { pr }
    @check.define_singleton_method(:ci_run) { nil }
    assert_equal 'pending', @check.report(seconds: 0).fetch(:state)
    @check.define_singleton_method(:ci_run) { { 'status' => 'completed', 'conclusion' => 'cancelled' } }
    assert_equal 'failed', @check.report(seconds: 0).fetch(:state)
  end

  def test_rechecks_after_events_and_timeout
    states = %w[PENDING PENDING SUCCESS]
    pr = @pr
    rollup = @rollup
    @check.define_singleton_method(:snapshot) do
      rollup['state'] = states.shift
      pr
    end
    @check.define_singleton_method(:ci_run) { { 'status' => 'completed', 'conclusion' => 'success' } }
    events = [:event, :timeout]
    @check.define_singleton_method(:wait) { |_| events.shift }
    assert_equal 'passed', @check.report.fetch(:state)
    assert_empty events
  end

  def test_timeout_does_not_turn_pending_into_success
    pr = @pr
    @rollup['state'] = 'PENDING'
    @check.define_singleton_method(:snapshot) { pr }
    @check.define_singleton_method(:wait) { |_| :timeout }
    assert_equal 'pending', @check.report.fetch(:state)
  end
end

class VerifyCookbookTest < Minitest::Test
  SCRIPT = File.expand_path('../scripts/verify-cookbook.rb', __dir__)

  def test_changed_files_and_lint_failure
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) do
        File.write('metadata.rb', '')
        system('git', 'init', '-q', exception: true)
        system('git', 'add', 'metadata.rb', exception: true)
        system('git', '-c', 'user.email=test@example.org', '-c', 'user.name=Test', '-c', 'commit.gpgsign=false',
               'commit', '-qm', 'fixture', exception: true)
        %w[markdownlint-cli2 yamllint chef cookstyle].each do |name|
          File.write(name, "#!/bin/sh\nexit 0\n")
          File.chmod(0o755, name)
        end
        env = { 'PATH' => "#{dir}:#{ENV.fetch('PATH')}" }
        File.write('notes here.md', '# Test')
        File.write('config.yaml', 'test: true')
        system('git', 'add', 'config.yaml', exception: true)
        output, status = Open3.capture2e(env, RbConfig.ruby, SCRIPT, 'HEAD')
        assert status.success?, output
        assert_includes output, 'markdownlint-cli2 ./notes here.md'
        assert_includes output, 'yamllint -- config.yaml'
        refute_includes output, 'cookstyle'
        File.write('metadata.rb', "name 'nfs'\n")
        output, status = Open3.capture2e(env, RbConfig.ruby, SCRIPT, 'HEAD')
        assert status.success?, output
        assert_includes output, 'chef exec rspec'
        File.write('markdownlint-cli2', "#!/bin/sh\nexit 1\n")
        _, status = Open3.capture2e(env, RbConfig.ruby, SCRIPT, 'HEAD')
        refute status.success?
      end
    end
  end
end
