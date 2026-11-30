# Outside a transaction: see IndexWhatsappFieldsOfMessages.
class IndexTeamTemplateAndReplyOfMessages < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  def change
    validate_foreign_key :messages, :team_templates
    validate_foreign_key :messages, column: :in_reply_to_id
    add_index :messages, :team_template_id, where: "team_template_id IS NOT NULL",
      algorithm: :concurrently, if_not_exists: true
    add_index :messages, :in_reply_to_id, where: "in_reply_to_id IS NOT NULL",
      algorithm: :concurrently, if_not_exists: true
  end
end
