# ChartWebPrem dependency audit

Repository: `archivv-nptel/chartwebprem`. Primary branch: `main`.

## Package sources

There are **zero active direct Git/GitHub URL package dependencies** in
`Gemfile`, `package.json`, and `docker/Dockerfile`:

- `Gemfile` uses `https://rubygems.org`; no gem uses a `git:` or `github:` source.
  The unused commented Git-source example was removed.
- All `dependencies` and `devDependencies` in `package.json` use npm registry
  versions or ranges. Repository, homepage, and bug-report URLs are metadata.
- `docker/Dockerfile` installs gems and npm packages from their registries and
  uses the standard Ruby and Node base images. GitHub issue URLs in comments
  describe historical build fixes; they do not install source repositories.
- `Gemfile.lock` has no `GIT` source, and `pnpm-lock.yaml` has no Git-source or
  direct GitHub tarball resolution.

Standard RubyGems and npm packages are not vendored. `node_modules/` remains
ignored and must never be committed. CI's reusable GitHub Actions, deployment
checkouts of this repository, and optional remote channel APIs are separate from
application package dependencies.

## Retained npm scope

These seven direct `@chatwoot/*` dependencies are ordinary npm registry packages.
Their names and imports remain unchanged for compatibility.

| Package | Declared version |
| --- | --- |
| `@chatwoot/captain-avatar` | `0.2.0` |
| `@chatwoot/jumpbar` | `^0.1.3` |
| `@chatwoot/ninja-keys` | `1.2.3` |
| `@chatwoot/pico-search` | `0.6.2` |
| `@chatwoot/prosemirror-schema` | `1.4.6` |
| `@chatwoot/utils` | `^0.0.58` |
| `@chatwoot/viz` | `^0.1.6` |

## Upstream Hub and UI requests

`DISABLE_TELEMETRY=true` is explicit in `.env.example` and is the default in both
Compose files and `ChatwootHub.disabled?`. Unset or blank values also keep Hub
services disabled. Set `DISABLE_TELEMETRY=false` only to opt in to upstream Hub
services intentionally.

When disabled, the shared Hub guard returns before collecting instance data or
making any HTTP request for version/billing sync, registration, events, or push
relay delivery. Enterprise inherits this guard, including development URL
overrides. `https://hub.2.chatwoot.com` remains the opt-in endpoint; changing a
base URL does not bypass the disabled state. Existing Enterprise billing and
licensing checks remain in place; disabling Hub sync does not grant a license.

The daily version job can still run locally, but its Hub sync makes no request
when disabled. Installer event reporting has been removed. The installer,
self-update script, and nginx template downloads use this fork's `main` branch.

`TESTIMONIAL_URL`, `META_RESTRICTION_STATUS_URL`, and `CHANGELOG_API_URL` default to
empty strings. Testimonial and changelog API clients return empty data without
calling Axios; status anchors are hidden when there is no URL. The dashboard and
signup views therefore do not fetch `testimonials.cdn.chatwoot.com`,
`status.chatwoot.com`, or `hub.2.chatwoot.com/changelogs` by default.

Browser Web Push and direct Firebase credentials remain supported. Upstream
mobile push relay delivery requires both Hub opt-in and
`ENABLE_PUSH_RELAY_SERVER=true`; without direct Firebase credentials or an enabled
relay, Super Admin's push test reports that delivery is skipped.

## Images and external services

Production Compose builds the application locally with `docker/Dockerfile`, tags
it `ghcr.io/archivv-nptel/chartwebprem:latest`, and uses `pull_policy: build` to
avoid fetching the application image first. There is no
`image: chatwoot/chatwoot:latest` reference in production Compose. Image publishing
workflows use GHCR under this fork's namespace; Codespace image references also
use the fork's namespace. Standard base images and the PostgreSQL/pgvector and
Redis service images remain external dependencies.

Optional third-party integrations still contact their configured providers when
used: WhatsApp/Meta Graph, Facebook, Instagram, Telegram, Twilio, Slack, TikTok,
LINE, Shopify, Google services/Dialogflow/Translate, OpenAI and other configured
AI providers, SMTP/IMAP and email providers, object storage, Firebase/APNs,
browser push endpoints, and configured webhooks. They require appropriate
credentials and network access. Configured error tracking, analytics, Gravatar,
CAPTCHA, and other optional services are independent of the Hub telemetry flag.
This is a standalone source fork, not an offline-only application.

## Licensing and compatibility

`LICENSE` and `enterprise/LICENSE` are preserved byte-for-byte. The root license
covers the MIT core subject to its listed exceptions; `enterprise/` remains under
its separate Enterprise license, including its production-use terms. Third-party
components retain their original licenses. Rebranding does not relicense any of
these components.

Default installation and brand names are `ChartWebPrem`; the default brand URLs
point to this repository. The Enterprise community-plan reconciliation defaults
match the core branding so that scheduled reconciliation cannot restore upstream
branding. Deploying YAML defaults alone does not rewrite existing settings; review
saved branding through Super Admin. Rails constants/module names, database
migrations, and `@chatwoot/*` imports are preserved.

## Verification of these changes

Checks ran with Ruby 3.4.13, Node 24.22.1, and pnpm 10.2.0 in the development
environment:

| Check | Result |
| --- | --- |
| Manifest/lockfile source audit | Zero direct Git/GitHub package dependencies; seven scoped npm packages |
| Production and development Compose rendering | Valid; telemetry defaults verified; production local build/tag/pull policy verified |
| Changed YAML files | 17 parsed successfully |
| Installer scripts | `bash -n` passed for both scripts |
| Focused backend suite with Enterprise enabled | 45 examples, 0 failures |
| Hub and notification specs with `DISABLE_ENTERPRISE=true` | 18 examples, 0 failures |
| Dashboard and authentication frontend API suites | 44 files, 189 tests passed |
| RuboCop on changed Ruby implementation/spec files | 9 files, no offenses |
| ESLint on changed JavaScript/Vue implementation/spec files | No errors; one pre-existing i18n raw-text warning in inbox `Settings.vue` |
| License, lockfile, migration, and import preservation | Verified; no `node_modules/` tracked |
| `git diff --check` | Passed |

The backend selection covers core/Enterprise Hub guards, push delivery and the
Super Admin push test, version checks, branding reconciliation, configuration
loading, and API authentication. The frontend selection includes regressions
asserting that disabled testimonial and changelog clients make no network calls.
Production image builds, remote GitHub Actions, and image publication are not
claimed as locally verified.
