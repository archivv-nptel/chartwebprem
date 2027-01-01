# Do not write uploaded contact rows to request parameter logs.
Rails.application.config.filter_parameters << lambda do |key, value, params|
  value.replace('[FILTERED]') if key == 'content' && value.is_a?(String) && params.key?('template_key')
end
