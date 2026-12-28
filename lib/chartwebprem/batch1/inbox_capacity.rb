# This limit applies across request instances in a process, including gRPC.
class Chartwebprem::Batch1::InboxCapacity
  LOCK = Mutex.new
  @count = 0

  def self.count
    LOCK.synchronize { @count }
  end

  def self.with_slot(maximum)
    LOCK.synchronize do
      available = [maximum, ActiveRecord::Base.connection_pool.size].min
      raise Chartwebprem::RuntimePrimitives::RateLimitError, 'Inbox backpressure' if @count >= available

      @count += 1
    end
    begin
      yield
    ensure
      LOCK.synchronize { @count -= 1 }
    end
  end
end
