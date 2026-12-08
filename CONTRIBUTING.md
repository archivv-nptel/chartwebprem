# Contributing to ChartWebPrem

Submit issues and pull requests to
[archivv-nptel/chartwebprem](https://github.com/archivv-nptel/chartwebprem), targeting
`main`. Read [AGENTS.md](AGENTS.md) for coding conventions and the
[README](README.md) for development setup.

Keep `LICENSE` and `enterprise/LICENSE` intact. Preserve Rails module names,
database migrations, and `@chatwoot/*` npm imports. Registry packages should be
installed normally; do not vendor them or commit `node_modules/`.

Run focused checks for the code you change:

```sh
eval "$(rbenv init -)"
bundle exec rspec spec/path/to/file_spec.rb
bundle exec rubocop path/to/changed_file.rb
pnpm test path/to/test.spec.js
pnpm exec eslint path/to/changed_file.js
```

Exercise both core and Enterprise extensions for shared behavior. Add regression
coverage for behavior changes, including disabled upstream-service paths. Include
a clear description and reproduction steps where relevant, and follow the ticket
and pull request conventions in `AGENTS.md`.

For dependency changes, update lockfiles with the repository's pinned tools and
review package provenance. [DEPENDENCY_AUDIT.md](DEPENDENCY_AUDIT.md) records the
standalone boundary and optional external services.
