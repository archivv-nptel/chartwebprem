class ApplicationCable::Connection < ActionCable::Connection::Base
  # Action Cable sends arrays of bytes as WebSocket binary frames.
  def transmit_article_change(change)
    websocket.transmit(JSON.generate(change).bytes)
  end
end
