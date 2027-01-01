require 'grpc'
require 'google/protobuf/descriptor_pb'

# Wire subset of authzed.api.v1.PermissionsService.CheckPermission. No tuple
# writes, caveat context, wildcard subjects or caller-provided tokens.
module Chartwebprem::AuthzedProtocol
  POOL = Google::Protobuf::DescriptorPool.new
  PACKAGE = 'authzed.api.v1'.freeze
  RPC = '/authzed.api.v1.PermissionsService/CheckPermission'.freeze

  def self.message(name, **fields)
    definitions = fields.map do |key, (number, type)|
      attributes = { name: key.to_s, number: number, label: :LABEL_OPTIONAL }
      if type.is_a?(String)
        attributes[:type] = :TYPE_MESSAGE
        attributes[:type_name] = ".#{PACKAGE}.#{type}"
      else
        attributes[:type] = type
      end
      Google::Protobuf::FieldDescriptorProto.new(**attributes)
    end
    Google::Protobuf::DescriptorProto.new(name: name, field: definitions)
  end

  MESSAGES = [
    message('ObjectReference', object_type: [1, :TYPE_STRING], object_id: [2, :TYPE_STRING]),
    message('SubjectReference', object: [1, 'ObjectReference']),
    message('ZedToken', token: [1, :TYPE_STRING]),
    message('Consistency', fully_consistent: [4, :TYPE_BOOL]),
    message('CheckPermissionRequest', consistency: [1, 'Consistency'], resource: [2, 'ObjectReference'],
                                      permission: [3, :TYPE_STRING], subject: [4, 'SubjectReference']),
    message('CheckPermissionResponse', checked_at: [1, 'ZedToken'], permissionship: [2, :TYPE_INT32])
  ].freeze
  FILE = Google::Protobuf::FileDescriptorProto.new(name: 'chartwebprem_authzed.proto', package: PACKAGE, syntax: 'proto3', message_type: MESSAGES)
  POOL.add_serialized_file(FILE.to_proto)
  # Materialize nested descriptors before decoding gRPC responses.
  TYPES = MESSAGES.to_h { |entry| [entry.name, POOL.lookup("#{PACKAGE}.#{entry.name}").msgclass] }.freeze
  REQUEST = TYPES.fetch('CheckPermissionRequest')
  RESPONSE = TYPES.fetch('CheckPermissionResponse')

  def self.request(tenant, user, resource, permission)
    kind = resource.is_a?(Conversation) ? 'conversation' : 'account'
    REQUEST.new(consistency: { fully_consistent: true }, permission: permission,
                resource: { object_type: kind, object_id: "#{tenant}:#{resource.id}" },
                subject: { object: { object_type: 'user', object_id: "#{tenant}:#{user}" } })
  end
end
