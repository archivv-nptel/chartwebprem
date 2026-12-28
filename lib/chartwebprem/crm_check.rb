require 'grpc'
require 'google/protobuf/wrappers_pb'

class Chartwebprem::CrmCheck
  include GRPC::GenericService

  self.marshal_class_method = :encode
  self.unmarshal_class_method = :decode
  self.service_name = 'chartwebprem.v1.CrmPolicy'
  rpc :Check, Google::Protobuf::BytesValue, Google::Protobuf::BytesValue

  TYPES = Chartwebprem::RuntimePrimitives
  FEATURE = 'R21-F05'.freeze

  def check(frame, call)
    Rails.application.executor.wrap do
      ActiveRecord::Base.connection_pool.with_connection { perform(frame.value, call.metadata.fetch('authorization', '')) }
    end
  rescue TYPES::RateLimitError
    raise GRPC::ResourceExhausted, 'Retry later'
  rescue TYPES::ConflictError
    raise GRPC::FailedPrecondition, 'Refresh the snapshot'
  rescue JSON::ParserError, TYPES::ValidationError
    raise GRPC::InvalidArgument, 'Invalid check'
  rescue TYPES::CircuitOpenError, Redis::BaseError, RedisClient::Error, ActiveRecord::ConnectionNotEstablished,
         ActiveRecord::ConnectionTimeoutError, Chartwebprem::CompositionRoot::MissingSecret
    raise GRPC::Unavailable, 'Check unavailable'
  rescue Pundit::NotAuthorizedError, TYPES::NotFoundError, TYPES::ForbiddenError, ActiveRecord::RecordNotFound
    raise GRPC::PermissionDenied, 'No access to CRM context'
  end

  private

  def perform(bytes, token)
    raise GRPC::Unauthenticated, 'A bearer ticket is required' unless token.start_with?('Bearer ')

    member = Chartwebprem::OperationTicket.member(FEATURE, token.delete_prefix('Bearer '))
    raise GRPC::PermissionDenied, 'Renew the ticket' unless member

    ticket = member.account.conversations.find_by!(display_id: decode(bytes))
    repo = Chartwebprem::Persistence::DomainRepository.new(account: member.account, user: member.user, feature: FEATURE,
                                                           signing_secret: Chartwebprem::CompositionRoot.signing_secret!)
    data = Chartwebprem::CrmContext.new(member, repo).read(ticket)
    Google::Protobuf::BytesValue.new(value: data.to_json)
  end

  def decode(bytes)
    raise TYPES::ValidationError if bytes.bytesize > 256

    params = JSON.parse(bytes)
    raise TYPES::ValidationError unless params.is_a?(Hash) && params.delete('schema_version').eql?(1) && params.keys == ['conversation_id']

    id = params['conversation_id']
    raise TYPES::ValidationError unless id.is_a?(Integer) && id.between?(1, 2_147_483_647)

    id
  end
end
