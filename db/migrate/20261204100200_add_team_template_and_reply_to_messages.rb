# - team_template: the modèle a message was written from, so it can be
#   routed as a reminder and sent with its buttons;
# - in_reply_to: the reminder a person's tap answers, found by WhatsApp's
#   context.id, never "the latest one"; forgotten if the reminder is
#   deleted.
# Nullable, no backfill. The foreign keys are added unchecked here, in a
# short transaction; they are checked, and the indexes built, without
# blocking writes in the next migration.
class AddTeamTemplateAndReplyToMessages < ActiveRecord::Migration[8.1]
  def change
    reversible { execute "SET LOCAL lock_timeout = '5s'" }
    change_table :messages, bulk: true do |t|
      t.bigint :team_template_id
      t.bigint :in_reply_to_id
    end
    add_foreign_key :messages, :team_templates, validate: false
    add_foreign_key :messages, :messages, column: :in_reply_to_id, on_delete: :nullify, validate: false
  end
end
