%w[storage-partitions postgres-object-store-partitioning-backup].each do |slug|
  scope "#{slug}/snapshots", controller: :storage_partitions do
    get '/', action: :index, as: nil
    post '/', action: :create, as: nil
    get 'stream', action: :stream, as: nil
    get ':id', action: :show, as: nil
    post ':id/restore', action: :restore, as: nil
    delete ':id', action: :destroy, as: nil
  end
end
