# frozen_string_literal: true

class Api::V2::Chartwebprem::I18nComplianceController < Api::V2::Chartwebprem::OperationsController
  FEATURE = ::Chartwebprem::Batch7::F33I18nCompliance::FEATURE_ID
  INPUT = %w[locale region consent messages].freeze

  def index
    render json: service.index, status: :ok
  end

  def create
    render_created(service.create(fields(INPUT, INPUT), key))
  end

  def update
    expected = version
    data = fields(%w[consent], %w[consent])
    render json: service.update(record_id, expected, data), status: :ok
  end

  def destroy
    expected = version
    raise ValidationError if @data.any?

    service.remove(record_id, expected)
    head :no_content
  end

  def export_thread
    expected = version
    names = %w[conversation_id]
    data = fields(names, names)
    render json: service.export_thread(record_id, expected, data), status: :ok
  end

  private

  def service
    @service ||= ::Chartwebprem::CompositionRoot.build_i18n_compliance(repo: repository, account: Current.account, user: Current.account_user.user)
  end
end
