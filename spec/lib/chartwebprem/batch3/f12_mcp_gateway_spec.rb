require 'rails_helper'

RSpec.describe Chartwebprem::Batch3::F12McpGateway do
  let(:catalog) { Chartwebprem::McpCatalog }
  let(:schema) do
    { 'type' => 'object', 'additionalProperties' => false, 'required' => ['count'], 'properties' => { 'count' => { 'type' => 'integer' } } }
  end
  let(:specification) { { 'inputSchema' => schema, 'outputSchema' => schema, 'version' => 1, 'mutating' => false } }
  let(:configured) { catalog.new(1) }

  around do |example|
    with_modified_env('CHARTWEBPREM_MCP_CATALOG' => { '1' => { 'lookup' => specification } }.to_json) { example.run }
  end

  it 'scopes discovery and pins both schema versions' do
    expect(described_class::CONTRACT_VERSION).to eq('contracts.mcp.gateway.v1')
    expect(catalog.new(2).list).to be_empty
    expect(configured.fetch('lookup', 1)).to include('name' => 'lookup', 'mutating' => false)
    expect { configured.fetch('lookup', 2) }.to raise_error(Chartwebprem::RuntimePrimitives::ConflictError)
  end

  it 'rejects remote references, open objects and unbounded lists at catalog load' do
    [{ '$ref' => 'https://example.test' }, { 'additionalProperties' => true },
     { 'properties' => { 'count' => { 'type' => 'array' } } }].each do |invalid|
      bad = specification.merge('inputSchema' => schema.merge(invalid))
      with_modified_env('CHARTWEBPREM_MCP_CATALOG' => { '1' => { 'tool' => bad } }.to_json) do
        expect { catalog.new(1) }.to raise_error(catalog::Unavailable)
      end
    end
  end

  it 'validates inputs and outputs independently' do
    expect { configured.validate!(specification, 'count' => 'one') }.to raise_error(Chartwebprem::RuntimePrimitives::ValidationError)
    expect { configured.output!(specification, 'count' => 1, 'extra' => true) }.to raise_error(catalog::BadOutput)
    expect(configured.output!(specification, 'count' => 1)).to eq('count' => 1)
  end

  it 'requires an operator-provided public key' do
    with_modified_env('CHARTWEBPREM_MCP_R22_PUBLIC_KEY' => '') do
      expect { Chartwebprem::McpCapability.new(1, 2).authorize!('invalid', 'review', 'id') }.to raise_error(catalog::Unavailable)
    end
  end
end
