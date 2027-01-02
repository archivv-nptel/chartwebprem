# frozen_string_literal: true

class Api::V2::Chartwebprem::PluginRuntimeController < Api::V2::Chartwebprem::OperationsController
  FEATURE = ::Chartwebprem::Batch7::F32PluginRuntime::FEATURE_ID
  INPUT = %w[slug origin].freeze

  def index
    render json: service.index, status: :ok
  end

  def create
    render_created(service.create(fields(INPUT + %w[capabilities], INPUT), key))
  end

  def update
    expected = version
    data = fields(%w[enabled], %w[enabled])
    render json: service.update(record_id, expected, data), status: :ok
  end

  def destroy
    expected = version
    raise ValidationError if @data.any?

    service.remove(record_id, expected)
    head :no_content
  end

  def read
    expected = version
    names = %w[conversation_id]
    data = fields(names, names)
    render json: service.read(record_id, expected, data), status: :ok
  end

  private

  def service
    @service ||= ::Chartwebprem::CompositionRoot.build_plugin_runtime(repo: repository, account: Current.account, user: Current.account_user.user)
  end
end
