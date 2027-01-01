# frozen_string_literal: true

class Api::V2::Chartwebprem::LightragGraphController < Api::V2::Chartwebprem::OperationsController
  FEATURE = ::Chartwebprem::Batch6::F28LightragGraph::FEATURE_ID

  def index
    render json: { items: service.choices }, status: :ok
  end

  def create
    input = fields(%w[seed_article_id max_hops], %w[seed_article_id])
    render json: service.query(input['seed_article_id'], input.fetch('max_hops', 2)), status: :ok
  end

  private

  def service
    ::Chartwebprem::CompositionRoot.build_lightrag(account: Current.account, user: Current.account_user.user, repo: repository)
  end
end
