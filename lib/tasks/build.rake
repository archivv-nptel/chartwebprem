# Precompile the widget SDK before the
# application and propagate failures so an old SDK can never mask a bad build.
task before_assets_precompile: :environment do
  sh 'pnpm', 'install', '--frozen-lockfile' unless ENV['VITE_RUBY_SKIP_ASSETS_PRECOMPILE_INSTALL'] == 'true'
  sh 'pnpm', 'run', 'build:sdk'
end

Rake::Task['assets:precompile'].enhance %w[before_assets_precompile]
