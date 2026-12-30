require 'grpc'
require 'google/protobuf/descriptor_pb'

# Build the server codecs from the same field numbers as the distributed proto.
module Chartwebprem::SdkProtocol
  PACKAGE = 'meridian.chartwebprem.v1'.freeze
  POOL = Google::Protobuf::DescriptorPool.new
  SCALARS = { 'int32' => :TYPE_INT32, 'uint32' => :TYPE_UINT32, 'string' => :TYPE_STRING }.freeze

  def self.field(key, attributes)
    wire = attributes.fetch('x-wire')
    kind = wire.delete_suffix('[]')
    opts = { name: key, number: attributes.fetch('x-field'),
             label: wire.end_with?('[]') ? :LABEL_REPEATED : :LABEL_OPTIONAL,
             type: SCALARS.fetch(kind, :TYPE_MESSAGE) }
    opts[:type_name] = ".#{PACKAGE}.#{kind}" if opts[:type] == :TYPE_MESSAGE
    Google::Protobuf::FieldDescriptorProto.new(**opts)
  end

  MESSAGES = Chartwebprem::SdkGateway::SCHEMA.dig('components', 'schemas').map do |name, shape|
    fields = shape.fetch('properties').map { |key, attrs| field(key, attrs) }
    Google::Protobuf::DescriptorProto.new(name: name, field: fields)
  end.freeze
  FILE = Google::Protobuf::FileDescriptorProto.new(name: 'account.proto', package: PACKAGE, syntax: 'proto3', message_type: MESSAGES)
  POOL.add_serialized_file(FILE.to_proto)
  TYPES = MESSAGES.to_h { |entry| [entry.name, POOL.lookup("#{PACKAGE}.#{entry.name}").msgclass] }.freeze
end
