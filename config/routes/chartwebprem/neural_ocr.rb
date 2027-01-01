# frozen_string_literal: true

%w[neural-ocr r34-neural-ocr-r43-attachment-ingestion].each do |slug|
  scope "#{slug}/jobs", controller: :neural_ocr do
    get '/', action: :index, as: nil
    post '/', action: :create, as: nil
    get ':id', action: :show, as: nil
    delete ':id', action: :destroy, as: nil
  end
end
