# Check external identities in the account before attaching them to a live inbox.
# A sample can only be removed while the contact is still owned by this import.
class Chartwebprem::ImportContacts
  include Chartwebprem::RuntimePrimitives

  def initialize(account, inbox_id)
    @account = account
    @inbox = account.inboxes.where(channel_type: %w[Channel::WebWidget Channel::Api]).find_by(id: inbox_id)
    raise NotFoundError unless @inbox
  end

  def import(row, sample:, template:)
    key = identifier(row, sample)
    contact = locate(row, key, sample, template)
    link = @inbox.contact_inboxes.find_or_create_by!(source_id: key) { |item| item.contact = contact }
    raise ConflictError unless link.contact_id == contact.id

    { 'id' => contact.id, 'link' => link.id, 'fingerprint' => digest(contact.reload, link.reload) }
  rescue ActiveRecord::RecordInvalid, ActiveRecord::RecordNotUnique
    raise ConflictError
  end

  def remove_sample(record)
    contact = @account.contacts.lock.find_by(id: record.fetch('id'))
    raise ConflictError unless contact && contact.identifier.to_s.start_with?('sample:')

    link = @inbox.contact_inboxes.lock.find_by(id: record.fetch('link'), contact_id: contact.id)
    raise ConflictError unless link
    raise ConflictError if contact.contact_inboxes.count != 1 || attached?(contact)
    raise ConflictError unless digest(contact, link) == record.fetch('fingerprint')

    link.destroy!
    contact.destroy!
  end

  private

  def locate(row, key, sample, template)
    contact = @account.contacts.lock.find_by(identifier: key)
    if contact
      raise ConflictError if sample || contact.email != row['email']

      return contact
    end
    raise ConflictError if @account.contacts.exists?(email: row['email'])

    @account.contacts.create!(name: row.fetch('name'), email: row.fetch('email'), identifier: key,
                              additional_attributes: { 'onboarding_template' => template })
  end

  def identifier(row, sample)
    namespace = sample ? 'sample' : 'external'
    "#{namespace}:#{Digest::SHA256.hexdigest(row.fetch('external_id'))}"
  end

  def digest(contact, link)
    Digest::SHA256.hexdigest([contact.attributes.sort, link.attributes.sort].to_json)
  end

  def attached?(contact)
    contact.conversations.exists? || contact.messages.exists? || contact.notes.exists? || contact.csat_survey_responses.exists? ||
      contact.company_id.present? || contact.avatar.attached? || contact.labels.exists?
  end
end
