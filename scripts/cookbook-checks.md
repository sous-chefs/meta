# Cookbook checks

## Before publishing

Run from a trusted cookbook checkout with a current base ref. Use the
checkout's usual Ruby and Chef environment, yamllint and markdownlint-cli2.

```sh
ruby ../meta/scripts/verify-cookbook.rb origin/main
```

Lint and test the working copies of files you intend to publish.
The script includes branch changes, staged and unstaged edits and new
non-ignored files. It checks tracked whitespace, lints changed Markdown
and YAML, and runs Cookstyle and ChefSpec for runtime or test changes.
It stops on failure. Run applicable Kitchen suites separately.

## Watch reviewed PRs

From the root of a trusted meta checkout, use Swamp with an authenticated
GitHub CLI that supports `gh event listen`. Pass up to 20 references as
`cookbook#number@full-reviewed-head-sha`. The two example PRs are merged.

```sh
mkdir -p .swamp
swamp workflow validate cookbook-ci
swamp workflow run cookbook-ci --json \
  --input 'prs:json=["nfs#185@bbcceef3bc13229da545f0120b13cbb9fee45212","etcd#218@d3ff7ab56704342d44d18c28b2d4fb50db97f6ab"]' \
  > .swamp/cookbook-report.json &&
  jq -ce '.jobs[].steps[].outputs.stdout | fromjson' .swamp/cookbook-report.json
```

Swamp runs four checks at a time. Each reads the aggregate GitHub state,
waits for suite, head or PR state events while pending and checks again
after five minutes if an event was missed. A workflow success means the
report ran. Read the individual results before deciding what to do.

* `passed` means the aggregate checks and the PR run of `ci.yml` passed
  for that SHA. Verify required
  workflows, review and merge permissions separately.
* `failed` needs diagnosis. Use `gh pr checks` on the reported URL.
* `pending` includes missing checks and skipped-only runs. Resume only
  these refs if you need to wait longer.
* `head-changed` needs fresh review. Leave `merged`, `closed` and
  `excluded` alone. The helper excludes drafts, non-main targets and
  conventional Release Please titles.

Treat a failed command or missing report as unknown. The workflow never
approves, merges, reruns jobs or publishes releases. For a single PR
without Swamp use `ruby scripts/pr-check.rb 'nfs#185@bbcceef3bc13229da545f0120b13cbb9fee45212'`.

Run `ruby test/cookbook_checks_test.rb` with Minitest for offline tests.
