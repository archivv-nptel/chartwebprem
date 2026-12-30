require 'rails_helper'

RSpec.context 'with the quality pipeline' do
  let(:workflow) { YAML.safe_load(Rails.root.join('.github/workflows/test_docker_build.yml').read) }
  let(:triggers) { workflow['on'] || workflow.fetch(true) }
  let(:job) { workflow.dig('jobs', 'test-build') }

  it 'keeps both native architectures in the PR gate and refreshes the shared cache on dependency changes' do
    expect(triggers.dig('pull_request', 'branches')).to include('main')
    expect(triggers['pull_request']).not_to have_key('paths')
    expect(triggers.dig('push', 'paths')).to include('Gemfile.lock', 'pnpm-lock.yaml', 'docker/Dockerfile')
    platforms = job.dig('strategy', 'matrix', 'include').to_h { |entry| entry.values_at('platform', 'runner') }
    expect(platforms).to eq('linux/amd64' => 'ubuntu-latest', 'linux/arm64' => 'ubuntu-22.04-arm')
  end

  it 'builds the production image without pushing it or persisting checkout credentials' do
    checkout = job['steps'].find { |step| step['name'] == 'Checkout' }
    build = job['steps'].find { |step| step['name'] == 'Build Docker image' }.fetch('with')
    expect(checkout.dig('with', 'persist-credentials')).to be(false)
    expect(build).to include('file' => 'docker/Dockerfile', 'push' => false, 'context' => '.')
    expect(build['cache-from']).to end_with('scope=${{ matrix.platform }}')
    expect(build['cache-to']).to end_with('scope=${{ matrix.platform }}')
    expect(job['steps']).to all(satisfy { |step| step['continue-on-error'] != true })
  end

  it 'locks both Alpine platforms and checks the runtime can load the native extensions' do
    lock = Bundler::LockfileParser.new(Rails.root.join('Gemfile.lock').read)
    %w[aarch64-linux-musl x86_64-linux-musl].each do |platform|
      expect(lock.platforms.map(&:to_s)).to include(platform)
      names = lock.specs.select { |spec| spec.platform.to_s == platform }.map(&:name)
      expect(names).to include('grpc', 'ffi', 'nokogiri')
    end
    recipe = Rails.root.join('docker/Dockerfile').read
    expect(recipe).not_to match(/force_ruby_platform/i)
    expect(recipe.split('COPY --from=pre-builder /app /app').last).to include('bundle exec ruby -rgrpc -rnokogiri -rffi')
  end
end
