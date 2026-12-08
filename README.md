# ChartWebPrem

ChartWebPrem is a standalone fork of Chatwoot maintained at
[archivv-nptel/chartwebprem](https://github.com/archivv-nptel/chartwebprem).
It provides a self-hosted customer support dashboard, live chat widgets,
inboxes, webhooks, channel integrations, help centers, and APIs.

<img src="./.github/screenshots/dashboard.png#gh-light-mode-only" width="100%" alt="Support dashboard in light mode"/>
<img src="./.github/screenshots/dashboard-dark.png#gh-dark-mode-only" width="100%" alt="Support dashboard in dark mode"/>

## Standalone defaults

- Installation and widget branding default to **ChartWebPrem**.
- `DISABLE_TELEMETRY=true` disables upstream Hub sync, telemetry, registration,
  and the Hub push relay. This is also the application default when unset.
- Signup testimonials, upstream status links, and the Hub changelog feed are disabled.
- Production Compose builds this checkout using `docker/Dockerfile` and tags the
  result `ghcr.io/archivv-nptel/chartwebprem:latest`. It does not pull a prebuilt
  Chatwoot application image.
- RubyGems and npm packages remain registry dependencies. See
  [DEPENDENCY_AUDIT.md](DEPENDENCY_AUDIT.md) for the seven retained `@chatwoot/*`
  packages, optional external services, and licensing details.

Rails module names, database identifiers, and npm import namespaces retain their
existing names for compatibility. Deploying new YAML defaults alone does not
rewrite saved settings; review the four branding values in
**Super Admin → Installation Configs** for an existing database. Community-plan
branding reconciliation also uses the ChartWebPrem defaults.

## Development

```sh
git clone --branch main https://github.com/archivv-nptel/chartwebprem.git
cd chartwebprem
cp .env.example .env
```

Use the Ruby and Node versions in `.ruby-version` and `.nvmrc`, and the pnpm
version in `package.json`. The application needs PostgreSQL 16 with pgvector,
Redis, and libvips. Set database/Redis connection details and a generated
`SECRET_KEY_BASE` in `.env` before starting.

```sh
eval "$(rbenv init -)"
bundle install
pnpm install --frozen-lockfile
bundle exec rails db:chatwoot_prepare
pnpm dev
```

`pnpm dev` uses Overmind and `Procfile.dev` to start Rails, Sidekiq, and Vite.
See [AGENTS.md](AGENTS.md) for the repository's development conventions and
[CONTRIBUTING.md](CONTRIBUTING.md) for contributing and verification commands.

## Production with Docker Compose

Copy `.env.example` to `.env`, set the public `FRONTEND_URL`, generate a secure
`SECRET_KEY_BASE`, and configure PostgreSQL and Redis credentials. Set the
PostgreSQL service password in `docker-compose.production.yaml` to match the
application's `POSTGRES_PASSWORD`. Configure a TLS reverse proxy for the Rails
port, which binds to `127.0.0.1:3000` by default.

```sh
docker compose -f docker-compose.production.yaml build rails sidekiq
docker compose -f docker-compose.production.yaml run --rm rails bundle exec rails db:chatwoot_prepare
docker compose -f docker-compose.production.yaml up -d rails sidekiq
```

Use a current Docker Compose plugin supporting `pull_policy: build`. Standard
Ruby/Node base images, PostgreSQL/pgvector, Redis, and registry packages still
require network access during installation or image creation.

Channel integrations such as WhatsApp, Facebook, Instagram, Telegram, Twilio,
Slack, and SMTP need their own configuration and credentials. Browser Web Push
and direct Firebase delivery remain available without Chatwoot Hub. The upstream
Hub push relay requires an explicit `DISABLE_TELEMETRY=false` opt-in as well as
`ENABLE_PUSH_RELAY_SERVER=true`.

## Repository and deployment tools

`main` is the primary branch. The installer and its update checks use this
repository, retain existing `chatwoot` system users/service names for compatibility,
and do not report installer events to Chatwoot Hub. The Ubuntu 18.04 installer is
legacy and is not a supported setup path for the current Ruby/Node versions.

Image publishing workflows target this repository's GitHub Container Registry
namespace using `GITHUB_TOKEN`; CE tags use `-ce`. CI workflows validate pushes to
`main` and `develop`. Optional hosted preview and integration workflows require
the fork's own services and secrets.

## Security and contributions

Report issues in this repository and follow [SECURITY.md](SECURITY.md) for
security reporting. Contributions and translations should be submitted to this
fork. Upstream Chatwoot documentation can still be useful for shared features,
but does not define this fork's branding, deployment, or defaults.

## Licensing and attribution

Chatwoot © 2017–2026 Chatwoot Inc. Original copyright and license notices are
preserved. See [LICENSE](LICENSE) for the MIT-licensed core and
[enterprise/LICENSE](enterprise/LICENSE) for the separate Enterprise terms.
Rebranding does not change those licenses or third-party package licenses.
