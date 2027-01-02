# frozen_string_literal: true

class Api::V2::Chartwebprem::SovereignBundleController < Api::V2::Chartwebprem::OperationsController
  FEATURE = ::Chartwebprem::Batch7::F31SovereignBundle::FEATURE_ID

  def index
    render json: { items: service.list }, status: :ok
  end

  def create
    data = fields(%w[manifest], %w[manifest])
    render_created(service.register(data['manifest'], key))
  end

  def update
    expected = version
    input = fields(%w[action_name receipt])
    raise ValidationError unless input.size == 1

    render json: service.transition(record_id, expected, input.transform_keys { |name| name == 'action_name' ? 'action' : name }), status: :ok
  end

  def destroy
    expected = version
    raise ValidationError if @data.any?

    service.remove(record_id, expected)
    head :no_content
  end

  private

  def service
    @service ||= ::Chartwebprem::CompositionRoot.build_sovereign(account: Current.account, user: Current.account_user.user, repo: repository)
  end
end
