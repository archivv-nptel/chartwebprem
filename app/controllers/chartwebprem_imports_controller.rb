# Only the page shell is public. All reads and writes go through the scoped API.
class ChartwebpremImportsController < ApplicationController
  def show
    response.headers['Cache-Control'] = 'private, no-store'
    render 'chartwebprem/imports', layout: false
  end
end
