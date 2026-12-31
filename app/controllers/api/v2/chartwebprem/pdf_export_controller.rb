class Api::V2::Chartwebprem::PdfExportController < Api::V2::Chartwebprem::OperationsController
  FEATURE = ::Chartwebprem::Batch5::F24PdfExport::FEATURE_ID

  def index
    render json: service.index
  end

  def create
    input = fields(%w[brand proof], %w[brand proof])
    render_created(service.submit(input['proof'], input['brand'], key))
  end

  def download
    send_data service.download(record_id), filename: "report-#{record_id}.pdf", type: 'application/pdf', disposition: 'attachment'
  end

  private

  def service
    ::Chartwebprem::CompositionRoot.build_exports(account: Current.account, user: Current.account_user.user, repo: repository)
  end
end
