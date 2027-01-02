# frozen_string_literal: true

class Api::V2::Chartwebprem::OfflinePwaController < Api::V2::Chartwebprem::OperationsController
  FEATURE = ::Chartwebprem::Batch7::F34OfflinePwa::FEATURE_ID
  INPUT = %w[device_id].freeze

  def index
    render json: service.index, status: :ok
  end

  def create
    render_created(service.create(fields(INPUT, INPUT), key))
  end

  def update
    expected = version
    data = fields(%w[push_enabled], %w[push_enabled])
    render json: service.update(record_id, expected, data), status: :ok
  end

  def destroy
    expected = version
    raise ValidationError if @data.any?

    service.remove(record_id, expected)
    head :no_content
  end

  def deliver
    expected = version
    names = %w[conversation_id text last_message_id]
    data = fields(names, names)
    render json: service.deliver(record_id, expected, data, key), status: :ok
  end

  private

  def service
    @service ||= ::Chartwebprem::CompositionRoot.build_offline_pwa(repo: repository, account: Current.account, user: Current.account_user.user)
  end
end
