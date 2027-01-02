# frozen_string_literal: true

%w[i18n-compliance full-i18n-rtl-regional-compliance-pack].each do |slug|
  scope "#{slug}/bundles", controller: :i18n_compliance do
    get '/', action: :index, as: nil
    post '/', action: :create, as: nil
    patch ':id', action: :update, as: nil
    delete ':id', action: :destroy, as: nil
    post ':id/export_thread', action: :export_thread, as: nil
  end
end
