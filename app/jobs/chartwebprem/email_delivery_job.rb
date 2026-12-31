# frozen_string_literal: true

class Chartwebprem::EmailDeliveryJob < ApplicationJob
  queue_as :default
  retry_on Chartwebprem::RuntimePrimitives::CircuitOpenError, wait: :polynomially_longer, attempts: 4, jitter: 0.15
  discard_on ActiveRecord::RecordNotFound, Chartwebprem::RuntimePrimitives::NotFoundError, Pundit::NotAuthorizedError

  def perform(tenant, id)
    relay = Chartwebprem::R25Relay.new(tenant)
    Chartwebprem::CompositionRoot.delivery_owner(tenant, id, relay).dispatch(id)
  end
end
