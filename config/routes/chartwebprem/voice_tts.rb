# frozen_string_literal: true

%w[voice-tts r02-multilingual-tts-r10-voice-command-mode].each do |slug|
  scope "#{slug}/sessions", controller: :voice_tts do
    get '/', action: :index, as: nil
    post '/', action: :create, as: nil
    get ':id/audio', action: :audio, as: nil
    post ':id/commands', action: :preview, as: nil
    patch ':id/commands', action: :confirm, as: nil
    delete ':id', action: :destroy, as: nil
  end
end
