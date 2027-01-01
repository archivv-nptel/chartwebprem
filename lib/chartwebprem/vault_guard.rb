class Chartwebprem::VaultGuard < Chartwebprem::RelationshipGuard
  private

  def query(input)
    input.permission = "vault_#{input.permission}"
    super
  end

  def denial_key(input)
    "vault:#{super}"
  end
end
