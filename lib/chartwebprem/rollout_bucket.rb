# MurmurHash3 x86_32, seed zero. Used only for stable rollout assignment.
module Chartwebprem::RolloutBucket
  MASK = 0xffff_ffff

  def self.rotate(value, bits)
    ((value << bits) | (value >> (32 - bits))) & MASK
  end

  def self.mix(word)
    (rotate((word * 0xcc9e_2d51) & MASK, 15) * 0x1b87_3593) & MASK
  end

  def self.hash32(value)
    bytes = value.b
    hash = 0
    bytes.unpack('V*').each do |word|
      hash = ((rotate(hash ^ mix(word), 13) * 5) + 0xe654_6b64) & MASK
    end
    tail = bytes.bytesize % 4
    hash ^= mix(bytes.byteslice(-tail, tail).ljust(4, "\0").unpack1('V')) if tail.positive?
    finish(hash ^ bytes.bytesize)
  end

  def self.finish(hash)
    hash = ((hash ^ (hash >> 16)) * 0x85eb_ca6b) & MASK
    hash = ((hash ^ (hash >> 13)) * 0xc2b2_ae35) & MASK
    hash ^ (hash >> 16)
  end

  def self.evaluate(flag, tenant, actor, disabled: false, now: Time.current.to_i)
    bucket = hash32([tenant, flag.fetch('environment'), flag.fetch('flag'), actor].to_json) % 10_000
    reason = if disabled
               'disabled'
             elsif flag.fetch('expires') <= now
               'expired'
             elsif bucket < flag.fetch('basis_points')
               'rollout'
             else
               'control'
             end
    { variant: reason == 'rollout' ? flag.fetch('variant') : 'control', reason: reason, bucket_bps: bucket,
      revision: flag.fetch('revision') }
  end
end
