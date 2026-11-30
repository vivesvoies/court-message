# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_05_100100) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "pg_catalog.plpgsql"

  # Custom types defined in this database.
  # Note that some types may not work with other database engines. Be careful if changing database.
  create_enum "message_status", ["inbound", "unsent", "submitted", "delivered", "rejected", "undeliverable", "expired", "failed", "deleted"]
  create_enum "user_role", ["user", "team_admin", "site_admin", "super_admin"]

  create_table "active_storage_attachments", force: :cascade do |t|
    t.string "name", null: false
    t.string "record_type", null: false
    t.bigint "record_id", null: false
    t.bigint "blob_id", null: false
    t.datetime "created_at", null: false
    t.index ["blob_id"], name: "index_active_storage_attachments_on_blob_id"
    t.index ["record_type", "record_id", "name", "blob_id"], name: "index_active_storage_attachments_uniqueness", unique: true
  end

  create_table "active_storage_blobs", force: :cascade do |t|
    t.string "key", null: false
    t.string "filename", null: false
    t.string "content_type"
    t.text "metadata"
    t.string "service_name", null: false
    t.bigint "byte_size", null: false
    t.string "checksum"
    t.datetime "created_at", null: false
    t.index ["key"], name: "index_active_storage_blobs_on_key", unique: true
  end

  create_table "active_storage_variant_records", force: :cascade do |t|
    t.bigint "blob_id", null: false
    t.string "variation_digest", null: false
    t.index ["blob_id", "variation_digest"], name: "index_active_storage_variant_records_uniqueness", unique: true
  end

  create_table "contacts", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "created_by_id"
    t.string "email"
    t.string "name"
    t.text "notes"
    t.bigint "notes_last_editor_id"
    t.datetime "notes_updated_at"
    t.string "phone"
    t.bigint "team_id", null: false
    t.datetime "updated_at", null: false
    t.string "origin", default: "agent", null: false
    t.datetime "blocked_at"
    t.bigint "blocked_by_id"
    t.datetime "sms_refused_at"
    t.bigint "whatsapp_recipient_id"
    t.string "preferred_channel"
    t.index ["blocked_by_id"], name: "index_contacts_on_blocked_by_id"
    t.index ["created_by_id"], name: "index_contacts_on_created_by_id"
    t.index ["notes_last_editor_id"], name: "index_contacts_on_notes_last_editor_id"
    t.index ["phone"], name: "index_contacts_on_phone"
    t.index ["team_id", "phone"], name: "index_contacts_on_team_id_and_phone", unique: true
    t.index ["team_id"], name: "index_contacts_on_team_id"
    t.index ["team_id"], name: "index_contacts_unidentified_by_team", where: "(((origin)::text = 'inbound'::text) AND ((name IS NULL) OR ((name)::text = ''::text)) AND (blocked_at IS NULL))"
    t.index ["whatsapp_recipient_id"], name: "index_contacts_on_whatsapp_recipient_id", where: "(whatsapp_recipient_id IS NOT NULL)"
  end

  create_table "conversations", force: :cascade do |t|
    t.bigint "contact_id", null: false
    t.datetime "created_at", null: false
    t.bigint "last_message_id"
    t.boolean "read", default: true
    t.datetime "updated_at", null: false
    t.index ["contact_id"], name: "index_conversations_on_contact_id", unique: true
    t.index ["last_message_id"], name: "index_conversations_on_last_message_id"
  end

  create_table "conversations_users", id: false, force: :cascade do |t|
    t.bigint "conversation_id", null: false
    t.bigint "user_id", null: false
    t.index ["conversation_id", "user_id"], name: "index_conversations_users_on_conversation_id_and_user_id", unique: true
    t.index ["user_id", "conversation_id"], name: "index_conversations_users_on_user_id_and_conversation_id", unique: true
  end

  create_table "memberships", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "team_id", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["team_id", "user_id"], name: "index_memberships_on_team_id_and_user_id", unique: true
    t.index ["team_id"], name: "index_memberships_on_team_id"
    t.index ["user_id"], name: "index_memberships_on_user_id"
  end

  create_table "message_attempts", force: :cascade do |t|
    t.bigint "message_id", null: false
    t.string "channel", null: false
    t.string "kind", null: false
    t.uuid "reference", default: -> { "gen_random_uuid()" }, null: false
    t.string "provider_message_id"
    t.string "status", default: "pending", null: false
    t.string "error_code"
    t.jsonb "error_details"
    t.string "billing_category"
    t.boolean "billable"
    t.decimal "price_cents", precision: 10, scale: 4
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.datetime "expires_at"
    t.index ["message_id"], name: "index_message_attempts_on_message_id"
    t.index ["message_id"], name: "index_message_attempts_one_pending_per_message", unique: true, where: "((status)::text = 'pending'::text)"
    t.index ["provider_message_id"], name: "index_message_attempts_on_provider_message_id", unique: true, where: "(provider_message_id IS NOT NULL)"
    t.index ["reference"], name: "index_message_attempts_on_reference", unique: true
  end

  create_table "messages", force: :cascade do |t|
    t.string "content"
    t.bigint "conversation_id", null: false
    t.datetime "created_at", null: false
    t.uuid "outbound_uuid"
    t.jsonb "provider_info"
    t.bigint "sender_id", null: false
    t.string "sender_type", null: false
    t.enum "status", default: "unsent", null: false, enum_type: "message_status"
    t.datetime "updated_at", null: false
    t.bigint "phone_line_id"
    t.datetime "claimed_at"
    t.string "channel", default: "sms", null: false
    t.boolean "channel_pinned", default: false, null: false
    t.jsonb "fields"
    t.datetime "event_at"
    t.bigint "whatsapp_template_id"
    t.string "provider_message_id"
    t.datetime "read_at"
    t.string "media_status"
    t.bigint "team_template_id"
    t.bigint "in_reply_to_id"
    t.datetime "held_at"
    t.index "((provider_info ->> 'modem_message_id'::text))", name: "index_messages_on_modem_message_id", where: "((provider_info ->> 'modem_message_id'::text) IS NOT NULL)"
    t.index ["conversation_id"], name: "index_messages_on_conversation_id"
    t.index ["held_at"], name: "index_messages_on_held_at", where: "(held_at IS NOT NULL)"
    t.index ["in_reply_to_id"], name: "index_messages_on_in_reply_to_id", where: "(in_reply_to_id IS NOT NULL)"
    t.index ["media_status", "created_at"], name: "index_messages_on_media_status_and_created_at", where: "(media_status IS NOT NULL)"
    t.index ["outbound_uuid"], name: "index_messages_on_outbound_uuid"
    t.index ["phone_line_id", "created_at"], name: "index_messages_on_unsent_sms_claimable", where: "((status = 'unsent'::message_status) AND ((channel)::text = 'sms'::text))"
    t.index ["phone_line_id"], name: "index_messages_on_phone_line_id"
    t.index ["provider_message_id"], name: "index_messages_on_provider_message_id", unique: true, where: "(provider_message_id IS NOT NULL)"
    t.index ["sender_type", "sender_id"], name: "index_messages_on_sender"
    t.index ["team_template_id"], name: "index_messages_on_team_template_id", where: "(team_template_id IS NOT NULL)"
    t.index ["whatsapp_template_id"], name: "index_messages_on_whatsapp_template_id", where: "(whatsapp_template_id IS NOT NULL)"
  end

  create_table "phone_lines", force: :cascade do |t|
    t.string "phone", null: false
    t.string "provider", default: "vonage", null: false
    t.bigint "sms_gateway_id"
    t.boolean "default", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "active", default: true, null: false
    t.bigint "fallback_phone_line_id"
    t.integer "fallback_after_minutes"
    t.datetime "last_modem_check_at"
    t.boolean "modem_ok"
    t.jsonb "modem_details"
    t.boolean "loopback_enabled", default: false, null: false
    t.string "loopback_code"
    t.datetime "loopback_requested_at"
    t.datetime "loopback_confirmed_at"
    t.bigint "inbound_team_id"
    t.string "whatsapp_phone_number_id"
    t.string "whatsapp_business_account_id"
    t.datetime "whatsapp_paused_at"
    t.string "whatsapp_paused_reason"
    t.index ["default"], name: "index_phone_lines_on_single_default", unique: true, where: "(\"default\" = true)"
    t.index ["fallback_phone_line_id"], name: "index_phone_lines_on_fallback_phone_line_id"
    t.index ["inbound_team_id"], name: "index_phone_lines_on_inbound_team_id"
    t.index ["phone"], name: "index_phone_lines_on_phone", unique: true
    t.index ["sms_gateway_id"], name: "index_phone_lines_on_sms_gateway_id"
    t.index ["whatsapp_phone_number_id"], name: "index_phone_lines_on_whatsapp_phone_number_id", unique: true, where: "(whatsapp_phone_number_id IS NOT NULL)"
  end

  create_table "sms_gateways", force: :cascade do |t|
    t.string "name", null: false
    t.string "token_digest", null: false
    t.datetime "last_seen_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["name"], name: "index_sms_gateways_on_name", unique: true
    t.index ["token_digest"], name: "index_sms_gateways_on_token_digest", unique: true
  end

  create_table "solid_queue_batch_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.bigint "batch_id", null: false
    t.datetime "created_at", null: false
    t.index ["batch_id"], name: "index_solid_queue_batch_executions_on_batch_id"
    t.index ["job_id"], name: "index_solid_queue_batch_executions_on_job_id", unique: true
  end

  create_table "solid_queue_batches", force: :cascade do |t|
    t.string "active_job_batch_id"
    t.string "description"
    t.text "on_finish"
    t.text "on_success"
    t.text "on_failure"
    t.text "metadata"
    t.integer "total_jobs", default: 0, null: false
    t.integer "completed_jobs", default: 0, null: false
    t.integer "failed_jobs", default: 0, null: false
    t.datetime "enqueued_at"
    t.datetime "finished_at"
    t.datetime "failed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["active_job_batch_id"], name: "index_solid_queue_batches_on_active_job_batch_id", unique: true
    t.index ["finished_at"], name: "index_solid_queue_batches_on_finished_at"
  end

  create_table "solid_queue_blocked_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.string "queue_name", null: false
    t.integer "priority", default: 0, null: false
    t.string "concurrency_key", null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.index ["concurrency_key", "priority", "job_id"], name: "index_solid_queue_blocked_executions_for_release"
    t.index ["expires_at", "concurrency_key"], name: "index_solid_queue_blocked_executions_for_maintenance"
    t.index ["job_id"], name: "index_solid_queue_blocked_executions_on_job_id", unique: true
  end

  create_table "solid_queue_claimed_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.bigint "process_id"
    t.datetime "created_at", null: false
    t.index ["job_id"], name: "index_solid_queue_claimed_executions_on_job_id", unique: true
    t.index ["process_id", "job_id"], name: "index_solid_queue_claimed_executions_on_process_id_and_job_id"
  end

  create_table "solid_queue_failed_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.text "error"
    t.datetime "created_at", null: false
    t.index ["job_id"], name: "index_solid_queue_failed_executions_on_job_id", unique: true
  end

  create_table "solid_queue_jobs", force: :cascade do |t|
    t.string "queue_name", null: false
    t.string "class_name", null: false
    t.text "arguments"
    t.integer "priority", default: 0, null: false
    t.string "active_job_id"
    t.datetime "scheduled_at"
    t.datetime "finished_at"
    t.string "concurrency_key"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "batch_id"
    t.index ["active_job_id"], name: "index_solid_queue_jobs_on_active_job_id"
    t.index ["batch_id"], name: "index_solid_queue_jobs_on_batch_id"
    t.index ["class_name"], name: "index_solid_queue_jobs_on_class_name"
    t.index ["finished_at"], name: "index_solid_queue_jobs_on_finished_at"
    t.index ["queue_name", "finished_at"], name: "index_solid_queue_jobs_for_filtering"
    t.index ["scheduled_at", "finished_at"], name: "index_solid_queue_jobs_for_alerting"
  end

  create_table "solid_queue_pauses", force: :cascade do |t|
    t.string "queue_name", null: false
    t.datetime "created_at", null: false
    t.index ["queue_name"], name: "index_solid_queue_pauses_on_queue_name", unique: true
  end

  create_table "solid_queue_processes", force: :cascade do |t|
    t.string "kind", null: false
    t.datetime "last_heartbeat_at", null: false
    t.bigint "supervisor_id"
    t.integer "pid", null: false
    t.string "hostname"
    t.text "metadata"
    t.datetime "created_at", null: false
    t.string "name", null: false
    t.index ["last_heartbeat_at"], name: "index_solid_queue_processes_on_last_heartbeat_at"
    t.index ["name", "supervisor_id"], name: "index_solid_queue_processes_on_name_and_supervisor_id", unique: true
    t.index ["supervisor_id"], name: "index_solid_queue_processes_on_supervisor_id"
  end

  create_table "solid_queue_ready_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.string "queue_name", null: false
    t.integer "priority", default: 0, null: false
    t.datetime "created_at", null: false
    t.index ["job_id"], name: "index_solid_queue_ready_executions_on_job_id", unique: true
    t.index ["priority", "job_id"], name: "index_solid_queue_poll_all"
    t.index ["queue_name", "priority", "job_id"], name: "index_solid_queue_poll_by_queue"
  end

  create_table "solid_queue_recurring_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.string "task_key", null: false
    t.datetime "run_at", null: false
    t.datetime "created_at", null: false
    t.index ["job_id"], name: "index_solid_queue_recurring_executions_on_job_id", unique: true
    t.index ["task_key", "run_at"], name: "index_solid_queue_recurring_executions_on_task_key_and_run_at", unique: true
  end

  create_table "solid_queue_recurring_tasks", force: :cascade do |t|
    t.string "key", null: false
    t.string "schedule", null: false
    t.string "command", limit: 2048
    t.string "class_name"
    t.text "arguments"
    t.string "queue_name"
    t.integer "priority", default: 0
    t.boolean "static", default: true, null: false
    t.text "description"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["key"], name: "index_solid_queue_recurring_tasks_on_key", unique: true
    t.index ["static"], name: "index_solid_queue_recurring_tasks_on_static"
  end

  create_table "solid_queue_scheduled_executions", force: :cascade do |t|
    t.bigint "job_id", null: false
    t.string "queue_name", null: false
    t.integer "priority", default: 0, null: false
    t.datetime "scheduled_at", null: false
    t.datetime "created_at", null: false
    t.index ["job_id"], name: "index_solid_queue_scheduled_executions_on_job_id", unique: true
    t.index ["scheduled_at", "priority", "job_id"], name: "index_solid_queue_dispatch_all"
  end

  create_table "solid_queue_semaphores", force: :cascade do |t|
    t.string "key", null: false
    t.integer "value", default: 1, null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["expires_at"], name: "index_solid_queue_semaphores_on_expires_at"
    t.index ["key", "value"], name: "index_solid_queue_semaphores_on_key_and_value"
    t.index ["key"], name: "index_solid_queue_semaphores_on_key", unique: true
  end

  create_table "team_templates", force: :cascade do |t|
    t.bigint "team_id", null: false
    t.string "key", null: false
    t.string "title", null: false
    t.text "body", null: false
    t.jsonb "fields", default: [], null: false
    t.jsonb "buttons", default: [], null: false
    t.integer "position", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["team_id", "key"], name: "index_team_templates_on_team_id_and_key", unique: true
  end

  create_table "teams", force: :cascade do |t|
    t.text "address"
    t.datetime "created_at", null: false
    t.text "desc"
    t.text "name", null: false
    t.text "slug", null: false
    t.datetime "updated_at", null: false
    t.bigint "phone_line_id"
    t.datetime "archived_at"
    t.string "default_channel", default: "sms", null: false
    t.jsonb "places", default: [], null: false
    t.index ["name"], name: "index_teams_on_name", unique: true
    t.index ["phone_line_id"], name: "index_teams_on_phone_line_id"
    t.index ["slug"], name: "index_teams_on_slug", unique: true
  end

  create_table "templates", force: :cascade do |t|
    t.text "content"
    t.datetime "created_at", null: false
    t.string "title"
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["user_id"], name: "index_templates_on_user_id"
  end

  create_table "users", force: :cascade do |t|
    t.datetime "confirmation_sent_at"
    t.string "confirmation_token"
    t.datetime "confirmed_at"
    t.datetime "created_at", null: false
    t.string "email", default: "", null: false
    t.string "encrypted_password", default: "", null: false
    t.datetime "invitation_accepted_at"
    t.datetime "invitation_created_at"
    t.integer "invitation_limit"
    t.datetime "invitation_sent_at"
    t.string "invitation_token"
    t.integer "invitations_count", default: 0
    t.bigint "invited_by_id"
    t.string "invited_by_type"
    t.string "name"
    t.string "phone"
    t.datetime "remember_created_at"
    t.datetime "reset_password_sent_at"
    t.string "reset_password_token"
    t.enum "role", default: "user", null: false, enum_type: "user_role"
    t.string "unconfirmed_email"
    t.datetime "updated_at", null: false
    t.index ["email"], name: "index_users_on_email", unique: true
    t.index ["invitation_token"], name: "index_users_on_invitation_token", unique: true
    t.index ["invited_by_id"], name: "index_users_on_invited_by_id"
    t.index ["invited_by_type", "invited_by_id"], name: "index_users_on_invited_by"
    t.index ["reset_password_token"], name: "index_users_on_reset_password_token", unique: true
  end

  create_table "whatsapp_events", force: :cascade do |t|
    t.jsonb "payload", null: false
    t.string "dedup_key"
    t.datetime "received_at", null: false
    t.datetime "processed_at"
    t.text "error"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "handled_items", default: [], null: false
    t.index ["dedup_key"], name: "index_whatsapp_events_on_dedup_key", unique: true, where: "(dedup_key IS NOT NULL)"
    t.index ["received_at"], name: "index_whatsapp_events_on_received_at"
    t.index ["received_at"], name: "index_whatsapp_events_unprocessed", where: "(processed_at IS NULL)"
  end

  create_table "whatsapp_recipients", force: :cascade do |t|
    t.bigint "phone_line_id", null: false
    t.string "bsuid"
    t.string "phone"
    t.string "profile_name"
    t.datetime "opted_in_at"
    t.string "opt_in_source"
    t.bigint "opted_in_by_id"
    t.datetime "stopped_at"
    t.bigint "stopped_by_id"
    t.datetime "last_inbound_at"
    t.datetime "unreachable_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["opted_in_by_id"], name: "index_whatsapp_recipients_on_opted_in_by_id"
    t.index ["phone_line_id", "bsuid"], name: "index_whatsapp_recipients_on_phone_line_id_and_bsuid", unique: true, where: "(bsuid IS NOT NULL)"
    t.index ["phone_line_id", "phone"], name: "index_whatsapp_recipients_on_phone_line_id_and_phone", unique: true, where: "(phone IS NOT NULL)"
    t.index ["stopped_by_id"], name: "index_whatsapp_recipients_on_stopped_by_id"
    t.check_constraint "bsuid IS NOT NULL OR phone IS NOT NULL", name: "whatsapp_recipients_identified"
  end

  create_table "whatsapp_spends", force: :cascade do |t|
    t.bigint "phone_line_id", null: false
    t.date "month", null: false
    t.decimal "cents", precision: 12, scale: 4, default: "0.0", null: false
    t.integer "paid_count", default: 0, null: false
    t.datetime "warned_at"
    t.datetime "exhausted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["phone_line_id", "month"], name: "index_whatsapp_spends_on_phone_line_id_and_month", unique: true
  end

  create_table "whatsapp_templates", force: :cascade do |t|
    t.string "whatsapp_business_account_id", null: false
    t.string "name", null: false
    t.string "language", null: false
    t.string "template_key"
    t.string "variant", default: "standard", null: false
    t.string "category", null: false
    t.string "status", default: "pending", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["whatsapp_business_account_id", "name", "language"], name: "index_whatsapp_templates_on_meta_name", unique: true
    t.index ["whatsapp_business_account_id", "template_key", "language", "variant"], name: "index_whatsapp_templates_on_modele", unique: true, where: "(template_key IS NOT NULL)"
  end

  add_foreign_key "active_storage_attachments", "active_storage_blobs", column: "blob_id"
  add_foreign_key "active_storage_variant_records", "active_storage_blobs", column: "blob_id"
  add_foreign_key "contacts", "teams"
  add_foreign_key "contacts", "users", column: "blocked_by_id"
  add_foreign_key "contacts", "users", column: "created_by_id"
  add_foreign_key "contacts", "users", column: "notes_last_editor_id"
  add_foreign_key "contacts", "whatsapp_recipients"
  add_foreign_key "conversations", "contacts"
  add_foreign_key "conversations", "messages", column: "last_message_id"
  add_foreign_key "memberships", "teams"
  add_foreign_key "memberships", "users"
  add_foreign_key "message_attempts", "messages"
  add_foreign_key "messages", "conversations"
  add_foreign_key "messages", "messages", column: "in_reply_to_id", on_delete: :nullify
  add_foreign_key "messages", "phone_lines"
  add_foreign_key "messages", "team_templates"
  add_foreign_key "messages", "whatsapp_templates"
  add_foreign_key "phone_lines", "phone_lines", column: "fallback_phone_line_id"
  add_foreign_key "phone_lines", "sms_gateways"
  add_foreign_key "phone_lines", "teams", column: "inbound_team_id"
  add_foreign_key "solid_queue_batch_executions", "solid_queue_batches", column: "batch_id", on_delete: :cascade
  add_foreign_key "solid_queue_batch_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_blocked_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_claimed_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_failed_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_ready_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_recurring_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_scheduled_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "team_templates", "teams"
  add_foreign_key "teams", "phone_lines"
  add_foreign_key "templates", "users"
  add_foreign_key "whatsapp_recipients", "phone_lines"
  add_foreign_key "whatsapp_recipients", "users", column: "opted_in_by_id"
  add_foreign_key "whatsapp_recipients", "users", column: "stopped_by_id"
  add_foreign_key "whatsapp_spends", "phone_lines"
end
