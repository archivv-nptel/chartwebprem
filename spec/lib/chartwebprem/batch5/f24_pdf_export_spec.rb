require 'rails_helper'

RSpec.describe Chartwebprem::Batch5::F24PdfExport do
  let(:renderer) { Chartwebprem::PdfRenderer.new }
  let(:report) { { 'from' => '2026-01-01T00:00:00Z', 'until' => '2026-01-08T00:00:00Z', 'counts' => { 'resolved' => 4, 'open' => 1 } } }

  it 'serializes deterministic HTML in the same order with escaped labels and a strict colour' do
    html = renderer.html(report, '#00BBFF')
    reordered = report.merge('counts' => { 'open' => 1, 'resolved' => 4 })
    expect(renderer.html(reordered, '#00bbff')).to eq(html)
    expect(html).to include('<th>resolved</th><td>4</td>')
    expect(renderer.html(report.merge('counts' => { '<img>' => 1 }), '#112233')).to include('&lt;img&gt;')
    expect { renderer.html(report, 'url(https://bad.test)') }.to raise_error(Chartwebprem::RuntimePrimitives::ValidationError)
  end
end
