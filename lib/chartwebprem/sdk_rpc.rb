require 'grpc'

class Chartwebprem::SdkRpc
  include GRPC::GenericService
  include Chartwebprem::RuntimePrimitives

  self.marshal_class_method = :encode
  self.unmarshal_class_method = :decode
  self.service_name = "#{Chartwebprem::SdkProtocol::PACKAGE}.AccountGateway"
  TYPES = Chartwebprem::SdkProtocol::TYPES

  rpc :ListCampaigns, TYPES.fetch('Page'), TYPES.fetch('Results')
  rpc :ListConversations, TYPES.fetch('Page'), TYPES.fetch('Results')
  rpc :ChangeStatus, TYPES.fetch('Change'), TYPES.fetch('Updated')
  rpc :InspectGrant, TYPES.fetch('Account'), TYPES.fetch('Grant')

  def list_campaigns(request, call)
    invoke('list_campaigns', 'Results', request, call)
  end

  def list_conversations(request, call)
    invoke('list_conversations', 'Results', request, call)
  end

  def change_status(request, call)
    invoke('change_status', 'Updated', request, call)
  end

  def inspect_grant(request, call)
    invoke('inspect_grant', 'Grant', request, call)
  end

  private

  def invoke(name, result, request, call)
    execute(name, result, request, call)
  rescue ValidationError
    raise GRPC::InvalidArgument, 'Invalid request'
  rescue AuthorizationError
    raise GRPC::Unauthenticated, 'Invalid credentials'
  rescue ForbiddenError, Pundit::NotAuthorizedError
    raise GRPC::PermissionDenied, 'Permission denied'
  rescue ActiveRecord::RecordNotFound
    raise GRPC::NotFound, 'Record missing'
  rescue ConflictError, ActiveRecord::RecordInvalid
    raise GRPC::Aborted, 'Write conflict'
  rescue RateLimitError
    raise GRPC::ResourceExhausted, 'Rate limited'
  rescue CircuitOpenError, Redis::BaseError, RedisClient::Error, Chartwebprem::CompositionRoot::MissingSecret,
         ActiveRecord::ConnectionNotEstablished, ActiveRecord::ConnectionTimeoutError
    raise GRPC::Unavailable, 'Service unavailable'
  end

  def execute(name, result, request, call)
    Rails.application.executor.wrap do
      ActiveRecord::Base.connection_pool.with_connection do
        data = request.to_h.stringify_keys
        data['after_id'] = request.after_id if request.is_a?(TYPES.fetch('Page'))
        reply = Chartwebprem::SdkGateway.new.call(name, call.metadata['authorization'], data)
        TYPES.fetch(result).new(**reply.deep_symbolize_keys)
      end
    end
  end
end
