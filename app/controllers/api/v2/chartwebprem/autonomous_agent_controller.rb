# frozen_string_literal: true

class Api::V2::Chartwebprem::AutonomousAgentController < Api::V2::Chartwebprem::OperationsController
  FEATURE = ::Chartwebprem::Batch7::F35AutonomousAgent::FEATURE_ID
  INPUT = %w[goal conversation_id].freeze

  def index
    render json: service.index, status: :ok
  end

  def create
    render_created(service.create(fields(INPUT, INPUT), key))
  end

  def update
    expected = version
    data = fields(%w[operation], %w[operation])
    render json: service.advance(record_id, expected, data.fetch('operation')), status: :ok
  end

  def destroy
    expected = version
    raise ValidationError if @data.any?

    service.remove(record_id, expected)
    head :no_content
  end

  private

  def service
    @service ||= ::Chartwebprem::CompositionRoot.build_autonomous_agent(repo: repository, account: Current.account, user: Current.account_user.user)
  end
end
