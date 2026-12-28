# frozen_string_literal: true

class Chartwebprem::RuntimePrimitives::TenantDegradedRegistry
  def degraded?(tenant_id)
    Redis::Alfred.get("chartwebprem:degraded:#{tenant_id}") == '1'
  end

  def set(tenant_id, enabled)
    key = "chartwebprem:degraded:#{tenant_id}"
    enabled ? Redis::Alfred.set(key, '1') : Redis::Alfred.delete(key)
  end
end
