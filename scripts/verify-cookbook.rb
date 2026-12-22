# frozen_string_literal: true

require 'open3'

# Run from the cookbook root. Include the branch, index, worktree and new files.
def paths(*args)
  data, status = Open3.capture2('git', *args)
  abort 'Cannot determine changed files' unless status.success?
  data.split("\0")
end

def check(*args)
  puts args.join(' ')
  abort "Failed: #{args.first}" unless system(*args)
end

abort 'Run from a cookbook root' unless File.file?('metadata.rb')
base = ARGV.fetch(0, 'origin/main')
abort 'Expected a base ref' if base.start_with?('-')
merge_base = paths('merge-base', base, 'HEAD').first.strip
check('git', 'diff', '--check', merge_base, '--')
check('git', 'diff', '--cached', '--check', merge_base, '--')
files = (paths('diff', '--no-renames', '--name-only', '-z', merge_base, '--') +
         paths('diff', '--cached', '--no-renames', '--name-only', '-z', merge_base, '--') +
         paths('ls-files', '--others', '--exclude-standard', '-z')).uniq

existing = files.select { |file| File.file?(file) }
markdown = existing.grep(/\.md$/i)
yaml = existing.grep(/\.ya?ml$/i)
unless markdown.empty?
  lint = ENV.fetch('PATH').split(File::PATH_SEPARATOR).any? { |dir| File.executable?(File.join(dir, 'markdownlint-cli2')) }
  command = lint ? ['markdownlint-cli2'] : %w(npx --no-install markdownlint-cli2)
  check(*command, *markdown.map { |file| "./#{file}" })
end
check('yamllint', '--', *yaml) unless yaml.empty?
if files.any? { |file| file.end_with?('.rb', '.erb') || file.start_with?('files/', 'templates/', 'test/') }
  check('cookstyle')
  check('chef', 'exec', 'rspec')
end
