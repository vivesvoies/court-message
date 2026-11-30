# == Schema Information
#
# Table name: conversations
#
#  id              :bigint           not null, primary key
#  read            :boolean          default(TRUE)
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  contact_id      :bigint           not null
#  last_message_id :bigint
#
# Indexes
#
#  index_conversations_on_contact_id       (contact_id) UNIQUE
#  index_conversations_on_last_message_id  (last_message_id)
#
# Foreign Keys
#
#  fk_rails_...  (contact_id => contacts.id)
#  fk_rails_...  (last_message_id => messages.id)
#
class Conversation < ApplicationRecord
  belongs_to :contact
  # Through the contact, so that lists preloading contact: :team (for_team,
  # for_user) get it without a query per conversation.
  delegate :team, to: :contact
  has_many :messages, -> { order(created_at: :asc) }, dependent: :destroy
  has_and_belongs_to_many :agents, class_name: "User"

  belongs_to :last_message, class_name: "Message", optional: true

  before_update :remember_new_last_message
  # On creation too: a conversation created with its first message (an SMS
  # from a number that had none) commits as a creation, and would otherwise
  # reach no list until its next message. One declaration: Rails keeps only
  # the last of after_create_commit/after_update_commit for a same method.
  after_commit :broadcast_list_update, on: %i[ create update ]
  after_rollback :forget_new_last_message

  # A team's conversations fall in two exclusive lists: its contacts', and
  # its unknown senders' (contacts an SMS created and nobody named yet). A
  # blocked contact's conversation is in neither. See Contact#unidentified?.
  UNIDENTIFIED_SQL = "contacts.origin = 'inbound' AND COALESCE(contacts.name, '') = ''".freeze

  scope :listed_for, ->(team) {
    includes({ contact: :team }, :last_message).references(:contacts)
      .where(contacts: { team_id: team.id, blocked_at: nil })
      .order(Arel.sql("COALESCE(messages.updated_at, conversations.updated_at) DESC"))
  }
  scope :for_team, ->(team) { listed_for(team).where.not(UNIDENTIFIED_SQL) }
  scope :for_user, ->(user, team) { for_team(team).where(id: user.conversation_ids) }
  scope :for_unknown_senders, ->(team) { listed_for(team).where(UNIDENTIFIED_SQL) }

  def self.find_preloaded(id)
    includes({ messages: :sender }, :contact, :agents).find(id)
  end

  def mark_as_read!
    update!(read: true)
  end

  def mark_as_unread!
    update!(read: false)
  end

  def timestamp
    last_message&.updated_at || updated_at
  end

  def title = contact.to_s

  def unread? = !read?

  def status = read? ? "read" : "unread"

  # The streams of the lists this conversation belongs to, as its contact is
  # now: the team's and its agents' for a known contact, the team's unknown
  # senders' for an unidentified one, none for a blocked one.
  def list_streams
    return [] if contact.blocked?
    return [ self.class.unknown_senders_stream(team) ] if contact.unidentified?

    [ "team_conversations_list_#{team.id}", *agents.map { |agent| "user_conversations_list_#{agent.id}" } ]
  end

  def self.unknown_senders_stream(team) = "team_unknown_conversations_list_#{team.id}"

  # Its contact was named, blocked or unblocked: off every list it may have
  # been on, then onto the ones it belongs to now. On a given stream the
  # remove always comes first, so a list never shows it twice.
  def broadcast_relist
    current = self.class.uncached { self.class.find_by(id:) }
    return unless current

    current.all_list_streams.each { |stream| current.broadcast_remove_to stream }
    current.list_streams.each do |stream|
      current.broadcast_prepend_to stream, partial: "conversations/conversation", locals: { conversation: current }
    end
  end

  # What the composer announces may have changed (the person wrote on
  # WhatsApp, an agent ticked a box on the contact, our SMS stopped or
  # started reaching them): its line is rendered again for open pages,
  # once the change is committed, so it renders what the database holds.
  def broadcast_composer_channel
    ActiveRecord.after_all_transactions_commit do
      broadcast_replace_later_to self, target: ActionView::RecordIdentifier.dom_id(self, :composer_channel),
        partial: "messages/channel", locals: { conversation: self }
    end
  end

  private

  # Only a new message moves a conversation to the top of the lists. Anything
  # else (read, unread, a delivery receipt touching it) refreshes it in place.
  # Deciding on read? instead made a manual "unread" jump to the top, where the
  # open conversation's list marked it read again.
  #
  # A transaction can save the conversation several times before its single
  # commit callback (an inbound SMS sets the last message, then unread), so the
  # new message is remembered until the commit.
  def remember_new_last_message
    @new_last_message = true if last_message_id_changed? && last_message_id.present?
  end

  def forget_new_last_message
    @new_last_message = false
  end

  def broadcast_list_update
    new_last_message = @new_last_message
    forget_new_last_message

    # Render what the database holds now, not this copy: it may predate
    # another request's change (an agent marked it unread while a colleague's
    # message was being saved), and would show the lists a status the
    # conversation no longer has.
    current = self.class.uncached { self.class.find_by(id:) }
    return unless current

    new_last_message ? current.broadcast_move_to_top : current.broadcast_refresh
  end

  protected

  def all_list_streams
    [ "team_conversations_list_#{team.id}", self.class.unknown_senders_stream(team),
      *agents.map { |agent| "user_conversations_list_#{agent.id}" } ]
  end

  # Every update of a conversation goes through the streams its lists already
  # follow, the team's and each agent's: one stream keeps its messages in
  # order, so a refresh cannot overtake the move before it (or the reverse),
  # and a remove cannot overtake its prepend and delete the new copy.
  def broadcast_move_to_top
    list_streams.each do |stream|
      broadcast_remove_to stream
      broadcast_prepend_to stream, partial: "conversations/conversation", locals: { conversation: self }
    end
  end

  def broadcast_refresh
    list_streams.each do |stream|
      broadcast_replace_to stream, partial: "conversations/conversation", locals: { conversation: self }
    end
  end
end
