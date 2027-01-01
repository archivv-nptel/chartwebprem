class Api::V2::Chartwebprem::OnboardingImporterController < Api::V2::Chartwebprem::OperationsController
  FEATURE = ::Chartwebprem::Batch4::F19OnboardingImporter::FEATURE_ID
  SOURCE = %w[inbox_id template_key content format mapping custom_graph sample].freeze

  def index
    render json: service.list
  end

  def show
    render json: service.get(record_id)
  end

  def dry_run
    render json: service.dry_run(fields(SOURCE, %w[inbox_id template_key]))
  end

  def create
    render_created service.create(fields(SOURCE, %w[inbox_id template_key]), key)
  end

  def update
    expected = version
    action = fields(%w[command], %w[command]).fetch('command')
    result = service.transition(record_id, expected, action)
    if action == 'start'
      ::Chartwebprem::ImportContactsJob.perform_later(Current.account.id, Current.account_user.user_id, record_id, result.dig(:record, :version))
    end
    render json: result
  end

  def destroy
    expected = version
    raise ValidationError if @data.any?

    service.discard(record_id, expected)
    head :no_content
  end

  private

  def service
    @service ||= ::Chartwebprem::CompositionRoot.build_onboarding(account: Current.account, user: Current.account_user.user)
  end
end
