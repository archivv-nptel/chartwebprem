# frozen_string_literal: true

require 'rails_helper'
require_relative '../../../script/sovereign_restore'

RSpec.describe SovereignRestore do
  it 'never attempts the exchange if the staged restore fails' do
    commands = []
    expect do
      described_class.new('support').restore('state.dump') do |*args|
        commands << args.first
        raise IOError if args.first == 'pg_restore'
      end
    end.to raise_error(IOError)
    expect(commands).to eq(%w[createdb pg_restore])
  end

  it 'refuses maintenance databases and unsafe names' do
    ['postgres', 'template0', 'template1', 'a"b', '', 'a' * 64].each do |name|
      expect { described_class.new(name) }.to raise_error(ArgumentError)
    end
  end
end
