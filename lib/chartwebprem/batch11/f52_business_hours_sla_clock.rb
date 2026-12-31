class Chartwebprem::Batch11::F52BusinessHoursSlaClock < Chartwebprem::TicketOperation
  FEATURE = 'R21-F52'.freeze
  DAY = 86_400

  def evaluate
    clock = Chartwebprem::SlaClock.lock.find_or_initialize_by(account_id: ticket.account_id, conversation_id: ticket.id)
    raise Conflict if clock.persisted? && clock.configuration_id != configuration.id

    clock.assign_attributes(configuration: configuration, account_user: member, conversation: ticket)
    recalculate(clock)
  end

  def recalculate(clock)
    @start = ticket.created_at.utc.to_i
    @stop = [now.to_i, clock.measured_at.to_i].max
    raise Invalid unless (@stop - @start).between?(0, 366 * DAY)

    waiting = ticket.snoozed? || ticket.resolved?
    @horizon = waiting ? @stop : @stop + (366 * DAY)
    result = calculate(ticket_pauses(clock, waiting))
    persist(clock, result, waiting)
    result.merge(clock: clock.snapshot)
  end

  private

  def calculate(adjustments)
    policy = settings('offices', 'pauses', 'target_minutes')
    target = integer(policy['target_minutes'], 1..527_040) * 60
    windows = combine(array(policy['offices'], 1..8).flat_map { |office| intervals(office) })
    measure(windows, combine(pause_windows(policy['pauses']) + adjustments), target)
  end

  def ticket_pauses(clock, waiting)
    if clock.new_record?
      return [] unless waiting

      return [[[ticket.status_changed_at.to_i, @start].max, @stop]]
    end

    clock.pauses.pluck(:started_at, :ended_at).map { |a, b| [a.to_i, b&.to_i || @stop] }
  end

  def clock_status(result, waiting)
    return 'breached' if result[:breached]
    return 'running' unless waiting

    ticket.resolved? ? 'resolved' : 'paused'
  end

  def persist(clock, result, waiting)
    deadline = result.delete(:deadline)
    refresh = result.delete(:next_check)
    status = clock_status(result, waiting)
    fresh = clock.new_record?
    clock.update!(configuration_version: configuration.version, measured_at: Time.at(@stop).utc,
                  target_seconds: result[:target_seconds], elapsed_seconds: result[:elapsed_seconds],
                  deadline_at: waiting ? nil : deadline, status: status, refresh_at: status == 'running' ? refresh : nil)
    clock.record_transition!(ticket, [ticket.status_changed_at || now, ticket.created_at].max) if fresh && waiting
  end

  def measure(windows, pauses, target)
    working = until_now(windows)
    effective = subtract(windows, pauses)
    elapsed = length(until_now(effective))
    seconds = length(working)
    { working_seconds: seconds, paused_seconds: seconds - elapsed, elapsed_seconds: elapsed, target_seconds: target,
      breached: elapsed > target, from_utc: @start, to_utc: @stop, intervals: working, pauses: until_now(pauses),
      deadline: instant_after(effective, target), next_check: instant_after(effective, target + 1) || Time.at(@stop + DAY).utc }
  end

  def until_now(intervals)
    intervals.filter_map { |a, b| [a, [b, @stop].min] if a < @stop && b > a }
  end

  def length(intervals)
    intervals.sum { |a, b| b - a }
  end

  def instant_after(intervals, seconds)
    intervals.each do |a, b|
      return Time.at(a + seconds).utc if b - a >= seconds

      seconds -= b - a
    end
    nil
  end

  # Both lists are normalized and ordered. A pause crossing midnight may cover
  # multiple shifts, so only discard it after its end has passed.
  def subtract(windows, pauses)
    result = []
    index = 0
    windows.each do |a, b|
      while index < pauses.length && pauses[index].first < b
        left, right = pauses[index]
        result << [a, left] if left > a
        a = [a, right].max
        break if right > b

        index += 1
      end
      result << [a, b] if a < b
    end
    result
  end

  def pause_windows(rows)
    combine(array(rows, 0..100).map do |pair|
      array(pair, 2..2)

      left, right = pair.map { |value| instant(value).to_i }
      raise Invalid unless left < right

      [[left, @start].max, [right, @horizon].min]
    end)
  end

  def combine(windows)
    windows.sort.each_with_object([]) do |(left, right), result|
      next if right <= left

      if result.empty? || result.last.last < left
        result << [left, right]
      else
        result.last[1] = [result.last.last, right].max
      end
    end
  end

  # Divide the UTC interval at actual offset changes. Projection of each piece
  # onto the civil calendar counts both folds, and no nonexistent local time.
  def intervals(office)
    validate_office!(office)
    zone = TZInfo::Timezone.get(office['zone'])
    return [] if @start == @horizon

    changes = zone.transitions_up_to(Time.at(@horizon).utc, Time.at(@start).utc).map { |change| change.at.to_i }
    [@start, *changes, @horizon].each_cons(2).flat_map do |left, right|
      offset = zone.period_for_utc(Time.at(left).utc).observed_utc_offset
      project(office, offset, left, right)
    end
  rescue TZInfo::InvalidTimezoneIdentifier
    raise Invalid
  end

  def project(office, offset, left, right)
    ((left + offset).div(DAY)..(right + offset).div(DAY)).flat_map do |day|
      midnight = (day * DAY) - offset
      daily(office, Time.at(day * DAY).utc, midnight).map { |a, b| [[a, left].max, [b, right].min] }
    end
  end

  def validate_office!(office)
    raise Invalid unless office.is_a?(Hash) && office.keys.sort == %w[holidays shifts zone] && office['zone'].is_a?(String)

    array(office['holidays'], 0..366).each { |day| validate_day!(day) }
    array(office['shifts'], 1..28).each do |shift|
      array(shift, 3..3)
      raise Invalid if shift[1] == shift[2]

      integer(shift[0], 0..6)
      integer(shift[1], 0..1439)
      integer(shift[2], 0..1440)
    end
  end

  def validate_day!(day)
    raise Invalid unless day.is_a?(String) && day.size == 10 && Date.iso8601(day).iso8601 == day
  rescue Date::Error
    raise Invalid
  end

  def daily(office, date, midnight)
    return [] if office['holidays'].include?(date.to_date.iso8601)

    office['shifts'].filter_map do |day, opening, closing|
      if day == date.wday
        [midnight + (opening * 60), midnight + ((closing > opening ? closing : 1440) * 60)]
      elsif (day + 1) % 7 == date.wday && closing < opening
        [midnight, midnight + (closing * 60)]
      end
    end
  end
end
