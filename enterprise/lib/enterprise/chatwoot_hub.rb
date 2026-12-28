module Enterprise::ChatwootHub
  def subscription_status
    InstallationConfig.find_by(name: 'INSTALLATION_SUBSCRIPTION_STATUS')&.value
  end

  def base_url
    return ENV.fetch('CHATWOOT_HUB_URL', super) if Rails.env.development?

    super
  end
end
