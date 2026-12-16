class AddSenderNameToContacts < ActiveRecord::Migration[8.1]
  # The index is built without blocking writes: inbound SMS create contacts.
  disable_ddl_transaction!

  def change
    # A named sender such as « ImmerFacile », which writes under a name rather
    # than a number: a super admin creates it in a team, whose agents then see
    # its SMS. Matched case-insensitively, so unique per team the same way.
    add_column :contacts, :sender_name, :string
    add_index :contacts, "team_id, lower(sender_name)", unique: true,
      name: "index_contacts_on_team_id_and_sender_name", where: "sender_name IS NOT NULL", algorithm: :concurrently
  end
end
