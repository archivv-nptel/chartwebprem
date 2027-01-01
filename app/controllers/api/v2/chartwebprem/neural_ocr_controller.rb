# frozen_string_literal: true

class Api::V2::Chartwebprem::NeuralOcrController < Api::V2::Chartwebprem::OperationsController
  FEATURE = ::Chartwebprem::Batch6::F30NeuralOcr::FEATURE_ID

  def index
    render json: { items: service.list }, status: :ok
  end

  def show
    render json: service.show(record_id), status: :ok
  end

  def create
    input = fields(%w[attachment_id], %w[attachment_id])
    render_created(service.create(input.fetch('attachment_id'), key))
  end

  def destroy
    expected = version
    raise ValidationError if @data.any?

    service.remove(record_id, expected)
    head :no_content
  end

  private

  def service
    @service ||= ::Chartwebprem::CompositionRoot.build_ocr(account: Current.account, user: Current.account_user.user, repo: repository)
  end
end
