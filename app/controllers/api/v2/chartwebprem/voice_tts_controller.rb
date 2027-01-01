# frozen_string_literal: true

class Api::V2::Chartwebprem::VoiceTtsController < Api::V2::Chartwebprem::OperationsController
  FEATURE = ::Chartwebprem::Batch6::F29VoiceTts::FEATURE_ID

  def index
    render json: { items: service.list }, status: :ok
  end

  def create
    input = fields(%w[utterance locale], %w[utterance locale])
    render_created(service.create(input['utterance'], input['locale'], key))
  end

  def audio
    chunks = service.stream(record_id)
    response.set_header('X-Accel-Buffering', 'no')
    response.set_header('Last-Modified', Time.current.httpdate)
    response.content_type = 'application/x-ndjson'
    self.response_body = chunks
  end

  def preview
    expected = version
    input = fields(%w[audio mime], %w[audio mime])
    render json: service.preview(record_id, expected, input, key), status: :ok
  end

  def confirm
    expected = version
    proof = validate_text(fields(%w[proof], %w[proof])['proof'], 2048)
    render json: service.confirm(record_id, expected, proof), status: :ok
  end

  def destroy
    expected = version
    raise ValidationError if @data.any?

    service.remove(record_id, expected)
    head :no_content
  end

  private

  def service
    @service ||= ::Chartwebprem::CompositionRoot.build_voice(repo: repository, account: Current.account, user: Current.account_user.user)
  end
end
