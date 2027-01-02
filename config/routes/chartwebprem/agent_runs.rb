# frozen_string_literal: true

%w[autonomous-agent self-optimizing-autonomous-domain-agent-v2].each do |slug|
  scope "#{slug}/runs", controller: :autonomous_agent do
    get '/', action: :index, as: nil
    post '/', action: :create, as: nil
    patch ':id', action: :update, as: nil
    delete ':id', action: :destroy, as: nil
  end
end
