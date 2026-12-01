require "test_helper"
require_relative "../support/whatsapp_sends"

class WhatsappTemplateStatusTest < ActiveSupport::TestCase
  include WhatsappSends
  include ActionMailer::TestHelper

  ACCOUNT = "102290129340398".freeze

  class TemplatesClient
    def initialize(answer) = @answer = answer
    def message_templates(_account_id) = @answer
  end

  def meta(*templates)
    TemplatesClient.new(WhatsappClient::Templates.new(outcome: :ok, templates:))
  end

  setup do
    create(:user, role: :super_admin)
    @line = whatsapp_line(whatsapp_business_account_id: ACCOUNT)
    create(:team_template, key: "rappel_rdv")
    @template = create(:whatsapp_template, name: "rappel_rdv", template_key: "rappel_rdv")
  end

  test "the sync adds Meta's templates, linking the one named as a modèle, and follows their status" do
    @template.destroy!

    counts = WhatsappTemplateStatus.sync!(client: meta(
      { "name" => "rappel_rdv", "language" => "fr", "status" => "PENDING", "category" => "UTILITY" },
      { "name" => "message_en_attente", "language" => "fr", "status" => "PENDING", "category" => "MARKETING" }
    ))

    assert_equal 2, counts[:created]
    linked = WhatsappTemplate.find_by!(name: "rappel_rdv")
    assert_equal [ "rappel_rdv", "pending", "utility" ], [ linked.template_key, linked.status, linked.category ]
    assert_nil WhatsappTemplate.find_by!(name: "message_en_attente").template_key

    assert_no_emails do
      WhatsappTemplateStatus.sync!(client: meta({ "name" => "rappel_rdv", "language" => "fr", "status" => "APPROVED", "category" => "UTILITY" }))
    end
    assert linked.reload.usable?
  end

  test "a template seen before its modèle was installed is linked to it at the next sync, once" do
    @template.update!(template_key: nil)
    other = create(:whatsapp_template, name: "rappel_atelier", template_key: nil)

    counts = WhatsappTemplateStatus.sync!(client: meta(
      { "name" => "rappel_rdv", "language" => "fr", "status" => "APPROVED", "category" => "UTILITY" },
      { "name" => "rappel_atelier", "language" => "fr", "status" => "APPROVED", "category" => "UTILITY" }
    ))

    assert_equal 1, counts[:linked]
    assert_equal "rappel_rdv", @template.reload.template_key
    assert_nil other.reload.template_key, "no modèle rappel_atelier on any team"
    assert_equal @template, WhatsappTemplate.usable_for(@line, "rappel_rdv", language: "fr")
    assert_equal 0, WhatsappTemplateStatus.sync!(client: meta({ "name" => "rappel_rdv", "language" => "fr", "status" => "APPROVED", "category" => "UTILITY" }))[:linked]
  end

  test "paused at Meta: no longer used, super admins emailed once, the health check rings while it lasts" do
    paused = meta({ "name" => "rappel_rdv", "language" => "fr", "status" => "PAUSED", "category" => "UTILITY" })

    assert_emails 1 do
      2.times { WhatsappTemplateStatus.sync!(client: paused) }
    end

    assert_equal "paused", @template.reload.status
    assert_nil WhatsappTemplate.usable_for(@line, "rappel_rdv", language: "fr")
    mail = ActionMailer::Base.deliveries.last
    assert_match "« rappel_rdv »", mail.subject
    assert_match "Meta l’a mis en pause", mail.body.to_s
    assert_match(/not usable \(paused, utility\)/, SmsGatewayHealthService.new.issues.map(&:to_s).grep(/WhatsApp template/).sole)
  end

  test "a template Meta no longer lists is disabled" do
    WhatsappTemplateStatus.sync!(client: meta)

    assert_equal "disabled", @template.reload.status
  end

  test "Meta unreachable: nothing changes" do
    failing = TemplatesClient.new(WhatsappClient::Templates.new(outcome: :error, error: "HTTP 500"))

    assert_equal 1, WhatsappTemplateStatus.sync!(client: failing)[:failed]
    assert @template.reload.usable?
  end

  test "Meta's webhook pauses it at once" do
    assert_emails 1 do
      receive_whatsapp(:template_status, event: "PAUSED")
    end
    assert_equal "paused", @template.reload.status

    receive_whatsapp(:template_status, event: "APPROVED")
    assert @template.reload.usable?

    receive_whatsapp(:template_status, event: "FLAGGED")
    assert @template.reload.usable?, "a warning only"
  end

  test "Meta's webhook moving it to marketing stops it" do
    event = nil
    assert_emails 1 do
      event = receive_whatsapp(:template_category, new_category: "MARKETING")
    end

    assert event.processed_at
    assert_equal "marketing", @template.reload.category
    assert_not @template.usable?
    assert_match "« marketing »", ActionMailer::Base.deliveries.last.body.to_s
  end

  test "a reminder billed as marketing stops the template at its first message" do
    conversation = reminder_conversation(line: @line)
    message = reminder_message(conversation)
    WhatsappProvider.new(client: FakeClient.new).submit(message)
    wamid = message.attempts.sole.provider_message_id

    receive_whatsapp(:status, wamid:, status: "sent", category: "utility", billable: true)
    assert @whatsapp_template.reload.usable?

    assert_emails 1 do
      receive_whatsapp(:status, wamid:, status: "delivered", category: "marketing", billable: true)
    end
    assert_equal "marketing", @whatsapp_template.reload.category
    reminder_message(conversation)
    assert_equal :reminder_unavailable, @route.reason
  end
end
