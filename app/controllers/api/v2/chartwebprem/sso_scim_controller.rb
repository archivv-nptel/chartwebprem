# frozen_string_literal: true

class Api::V2::Chartwebprem::SsoScimController < Api::V2::Chartwebprem::OperationsController
  FEATURE = ::Chartwebprem::Batch6::F27SsoScim::FEATURE_ID
  INPUT = %w[provider issuer external_id user_id group_mappings].freeze

  rescue_from CircuitOpenError do
    render json: { code: 'OWN19_PROVIDER_UNAVAILABLE', retryable: true, fallback: 'manual', degraded_fallback_used: true,
                   correlation_id: request.request_id }, status: :service_unavailable
  end

  def index
    render json: { items: service.list }, status: :ok
  end

  def show
    render json: service.show(record_id), status: :ok
  end

  def create
    render_created(service.bind(fields(INPUT, INPUT), key))
  end

  def update
    expected = version
    input = fields(%w[group_mappings enqueue], %w[group_mappings])
    groups = input.fetch('group_mappings')
    if input.key?('enqueue')
      raise ValidationError unless input['enqueue'] == true

      render json: service.queue_change(record_id, expected, groups, key), status: :accepted
    else
      render json: service.change(record_id, expected, groups: groups), status: :ok
    end
  end

  def destroy
    expected = version
    raise ValidationError if @data.any?

    render json: service.change(record_id, expected, groups: nil), status: :ok
  end

  private

  def service
    ::Chartwebprem::CompositionRoot.build_sso_scim(repo: repository, account: Current.account, user: Current.account_user.user)
  end
end
