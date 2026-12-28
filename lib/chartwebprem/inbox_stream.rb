require 'grpc'
require 'google/protobuf/wrappers_pb'

class Chartwebprem::InboxStream
  include GRPC::GenericService

  self.marshal_class_method = :encode
  self.unmarshal_class_method = :decode
  self.service_name = 'chartwebprem.v1.Omnichannel'
  rpc :Ingest, stream(Google::Protobuf::BytesValue), stream(Google::Protobuf::BytesValue)

  TYPES = Chartwebprem::RuntimePrimitives
  INPUTS = %w[channel body sender thread_id expected_sha256].freeze

  def ingest(frames, call)
    ticket = call.metadata['authorization'].to_s.delete_prefix('Bearer ')
    frames.lazy.map do |frame|
      Rails.application.executor.wrap do
        ActiveRecord::Base.connection_pool.with_connection { acknowledge(frame, ticket) }
      end
    end
  end

  private

  def acknowledge(frame, ticket)
    member = Chartwebprem::OperationTicket.member('R21-F02', ticket)
    raise GRPC::PermissionDenied, 'Renew the inbox ticket' unless member

    input = decode(frame.value)
    result = service(member).create_message(tenant_id: member.account_id.to_s, actor_id: member.user_id, **input)
    Google::Protobuf::BytesValue.new(value: result.fetch(:event).to_json)
  rescue TYPES::RateLimitError
    raise GRPC::ResourceExhausted, 'Retry later'
  rescue TYPES::ConflictError
    raise GRPC::AlreadyExists, 'Conflicting idempotency key'
  rescue JSON::ParserError, TYPES::ValidationError
    raise GRPC::InvalidArgument, 'Invalid inbox message'
  rescue TYPES::CircuitOpenError, Redis::BaseError, RedisClient::Error, ActiveRecord::ConnectionNotEstablished,
         ActiveRecord::ConnectionTimeoutError, Chartwebprem::CompositionRoot::MissingSecret
    raise GRPC::Unavailable, 'Retry with the original key'
  rescue Pundit::NotAuthorizedError, TYPES::NotFoundError
    raise GRPC::PermissionDenied, 'Access revoked'
  end

  def decode(bytes)
    raise TYPES::ValidationError if bytes.bytesize > 262_144

    data = JSON.parse(bytes)
    raise TYPES::ValidationError unless data.is_a?(Hash) && data.delete('schema_version').eql?(1)

    key = data.delete('idempotency_key')
    raise TYPES::ValidationError unless key.is_a?(String) && key.match?(/\A[!-~]{1,128}\z/)
    raise TYPES::ValidationError unless valid_fields?(data)

    data.symbolize_keys.merge(idempotency_key: key)
  end

  def valid_fields?(data)
    return false if (data.keys - INPUTS).any? || (%w[channel body expected_sha256] - data.keys).any?

    valid_text?(data) && data['expected_sha256'].match?(/\A[0-9a-f]{64}\z/i)
  end

  def valid_text?(data)
    data.all? do |name, value|
      value.is_a?(String) && value.present? && value.exclude?("\0") && value.bytesize <= (name == 'body' ? 131_072 : 255)
    end
  end

  def service(member)
    repo = Chartwebprem::Persistence::DomainRepository.new(account: member.account, user: member.user, feature: 'R21-F02',
                                                           signing_secret: Chartwebprem::CompositionRoot.signing_secret!)
    Chartwebprem::Batch1::F02OmnichannelInbox.new(repo: repo)
  end
end
