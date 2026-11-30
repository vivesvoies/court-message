require "test_helper"
require_relative "../support/whatsapp_sends"

class WhatsappProviderTest < ActiveSupport::TestCase
  include WhatsappSends
  include ActionMailer::TestHelper

  setup do
    @conversation = whatsapp_conversation
    @message = agent_message(@conversation)
  end

  def submit(message = @message, *answers, kind: "text", &during)
    @client = FakeClient.new(*answers, &during)
    WhatsappProvider.new(client: @client).submit(message, kind:)
  end

  test "sends free text inside the window, with our reference, and records Meta's id" do
    result = submit

    assert_equal :accepted, result.outcome
    call = @client.calls.sole
    assert_equal @line.whatsapp_phone_number_id, call[:phone_number_id]
    assert_equal "33639980041", call[:payload][:to]
    assert_equal({ body: @message.content, preview_url: false }, call[:payload][:text])

    attempt = @message.attempts.sole
    assert_equal call[:payload][:biz_opaque_callback_data], attempt.reference
    assert_equal "accepted", attempt.status
    assert_equal attempt.provider_message_id, @message.reload.provider_message_id
    assert @message.submitted_status?
    assert_equal attempt.reference, @message.provider_info.dig("submission", "reference")
  end

  test "a message is sent once: a second submit finds the first one's attempt" do
    submit
    second = submit

    assert_equal :pending, second.outcome
    assert_empty @client.calls, "the second submit called Meta"
    assert_equal 1, @message.attempts.count
  end

  test "two clicks at once: the one that finds a pending attempt sends nothing" do
    second = nil
    submit { second = WhatsappProvider.new(client: FakeClient.new).submit(Message.find(@message.id)) }

    assert_equal :pending, second.outcome
    assert_equal 1, @message.attempts.count
  end

  test "a crash after the attempt was saved leaves it pending, and nothing sends it again" do
    assert_raises(Interrupt) { submit { raise Interrupt } }
    assert_equal "pending", @message.attempts.sole.status
    assert @message.reload.unsent_status?

    again = submit

    assert_equal :pending, again.outcome
    assert_empty @client.calls
  end

  test "a timeout leaves the attempt pending and the message unsent, flagged after 10 minutes" do
    result = submit(@message, :undetermined)

    assert_equal :undetermined, result.outcome
    assert_equal "pending", @message.attempts.sole.status
    assert @message.reload.unsent_status?
    assert_not WhatsappProvider.answer_lost?(@message)
    assert WhatsappProvider.answer_lost?(@message, 11.minutes.from_now)
    assert_equal :pending, submit.outcome, "nothing automatic sends it again"
  end

  test "a lost answer is settled by Meta's sent webhook, found by our reference" do
    result = submit(@message, :undetermined)

    receive_whatsapp(:status, wamid: "wamid.late", status: "sent", reference: result.attempt.reference)

    assert_equal "wamid.late", result.attempt.reload.provider_message_id
    assert @message.reload.submitted_status?
  end

  test "Meta's answer coming after its own delivered webhook moves nothing backwards" do
    submit do |payload|
      # The webhooks overtake the answer: the attempt is found by reference.
      receive_whatsapp(:status, wamid: "wamid.fast", status: "delivered", reference: payload[:biz_opaque_callback_data])
    end

    assert @message.reload.delivered_status?
    assert_equal "delivered", @message.attempts.sole.status
    assert_equal "wamid.fast", @message.provider_message_id
  end

  test "a person without WhatsApp is marked unreachable, and SMS takes over" do
    result = submit(@message, meta_refuses(131026))

    assert_equal :refused, result.outcome
    assert_equal :person, result.error_kind
    assert_equal :sms, result.fallback
    assert @recipient.reload.unreachable?
    assert_equal "refused", @message.attempts.sole.status
    message = @message.reload
    assert message.sms_channel?
    assert message.channel_pinned?
  end

  test "a window Meta says is closed sends the message by SMS" do
    assert_equal :sms, submit(@message, meta_refuses(131047)).fallback
    assert @message.reload.sms_channel?
    assert_not @recipient.reload.unreachable?
  end

  test "an account error switches WhatsApp off on the line, tells super admins once, and SMS takes over" do
    create(:user, role: "super_admin")

    assert_emails 1 do
      assert_equal :sms, submit(@message, meta_refuses(190)).fallback
      other = agent_message(Conversation.find(@conversation.id))
      assert other.sms_channel?, "routing no longer picks WhatsApp on a paused line"
    end
    assert @line.reload.whatsapp_paused_at
    assert_equal "Meta error 190", @line.whatsapp_paused_reason
  end

  test "a temporary refusal rests in « Message non distribué », with its code, for « Réessayer »" do
    result = submit(@message, meta_refuses(131056))

    assert_equal :temporary, result.error_kind
    assert_nil result.fallback
    message = @message.reload
    assert message.whatsapp_channel?
    assert message.failed_status?
    assert message.retryable?
    assert_equal "131056", message.provider_info.dig("delivery_report", "error", "code")
  end

  test "a request that never reached Meta is « Message non distribué »" do
    result = submit(@message, :not_sent)

    assert_equal :not_sent, result.error_kind
    assert @message.reload.failed_status?
    assert_equal "refused", @message.attempts.sole.status, "nothing left: no pending attempt to hold it"
  end

  test "a missing token switches WhatsApp off on the line, and SMS takes over: « Réessayer » would only fail again" do
    no_token = WhatsappClient::Answer.new(outcome: :not_sent, setup: true, error_title: "WHATSAPP_ACCESS_TOKEN is not set")

    result = submit(@message, no_token)

    assert_equal :sms, result.fallback
    assert @line.reload.whatsapp_paused_at
    assert_match "WHATSAPP_ACCESS_TOKEN", @line.whatsapp_paused_reason
  end

  test "a person our SMS don't reach: a refusal ends « Message non distribué », and the conversation unread" do
    @contact.update_columns(sms_refused_at: Time.current)
    @conversation.update!(read: true)

    result = submit(@message, meta_refuses(131026))

    assert_equal :undelivered, result.fallback
    message = @message.reload
    assert message.undeliverable_status?
    assert message.whatsapp_channel?
    assert_not @conversation.reload.read
  end

  test "a window that closed before the send: SMS, and Meta is never called" do
    @recipient.update!(last_inbound_at: 25.hours.ago)

    result = submit

    assert_equal :walled, result.outcome
    assert_empty @client.calls
    assert @message.reload.sms_channel?
  end

  test "a line Meta switched off after routing: SMS, and Meta is never called" do
    @line.pause_whatsapp!("Meta error 190")

    result = submit

    assert_equal :line, result.reason
    assert_empty @client.calls
    assert @message.reload.sms_channel?
  end

  test "is the only caller of Meta's messages endpoint" do
    callers = Dir[Rails.root.join("{app,lib,config}/**/*.rb")].select do |file|
      File.read(file).match?(/\.send_message\(|graph\.facebook\.com/)
    end.map { |file| Pathname(file).relative_path_from(Rails.root).to_s }

    assert_equal %w[app/providers/whatsapp_provider.rb app/services/whatsapp_client.rb], callers.sort
  end

  class PaidSendsTest < ActiveSupport::TestCase
    include WhatsappSends

    setup do
      @conversation = whatsapp_conversation(wrote: 3.days.ago)
      @contact.update!(preferred_channel: "whatsapp")
      @template = create(:whatsapp_template, whatsapp_business_account_id: "WABA", name: "rappel_rdv", status: "approved")
    end

    def reminder
      create(:outbound_message, conversation: @conversation, channel: :whatsapp, phone_line: @line, status: :unsent,
        whatsapp_template: @template, fields: { "date" => "mardi 1er décembre", "heure" => "14 h 30" })
    end

    def submit_template(message = reminder, *answers)
      @client = FakeClient.new(*answers)
      WhatsappProvider.new(client: @client).submit(message, kind: "template")
    end

    def with_env(values)
      previous = values.keys.index_with { |key| ENV[key] }
      values.each { |key, value| ENV[key] = value }
      yield
    ensure
      previous.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
    end

    test "reserves a paid send's price on the line's month, and names the fields" do
      result = submit_template

      assert_equal :accepted, result.outcome
      template = @client.calls.sole[:payload][:template]
      assert_equal "rappel_rdv", template[:name]
      assert_equal "heure", template[:components].first[:parameters].last[:parameter_name]
      spend = WhatsappSpend.find_by!(phone_line: @line, month: WhatsappSpend.month_of(Time.current))
      assert_equal 3, spend.cents
      assert_equal 1, spend.paid_count
    end

    test "gives the price back when Meta refuses" do
      submit_template(reminder, meta_refuses(131056))

      assert_equal 0, WhatsappSpend.sole.cents
    end

    test "the kill switch stops paid sends before Meta is called" do
      with_env("WHATSAPP_PAID_SENDS" => "off") do
        result = submit_template

        assert_equal :paid_sends_off, result.reason
        assert_empty @client.calls
      end
    end

    test "never more than 3 paid sends to one person in 24 hours" do
      3.times { assert_equal :accepted, submit_template.outcome }

      result = submit_template

      assert_equal :person_cap, result.reason
      assert_empty @client.calls
    end

    test "the monthly budget stops paid sends, and free replies continue" do
      with_env("WHATSAPP_MONTHLY_BUDGET_EUR" => "0.05") do
        assert_equal :accepted, submit_template.outcome
        result = submit_template

        assert_equal :budget, result.reason
        assert_empty @client.calls
        assert_equal 3, WhatsappSpend.sole.cents

        @recipient.update!(last_inbound_at: 1.minute.ago)
        assert_equal :accepted, WhatsappProvider.new(client: FakeClient.new).submit(agent_message(@conversation)).outcome
      end
    end

    test "never starts on WhatsApp with a person whose channel is SMS, and it costs nothing" do
      @contact.update!(preferred_channel: "sms")

      result = submit_template
      assert_equal :sms_preferred, result.reason
      assert_empty @client.calls
      assert_equal 0, WhatsappSpend.where(phone_line: @line).sum(:cents)
    end

    test "a paid send follows the team's default when the person has no channel of their own" do
      @contact.update!(preferred_channel: nil)
      assert_equal :sms_preferred, submit_template.reason, "teams start on SMS unless said otherwise"

      @contact.team.update!(default_channel: "whatsapp")
      assert_equal :accepted, submit_template.outcome
    end

    test "a choice of SMS committed while the reminder waits wins over the one it was created under" do
      message = reminder
      Contact.where(id: @contact.id).update_all(preferred_channel: "sms")

      assert_equal :sms_preferred, submit_template(message).reason
    end

    test "the kill switch spends nothing" do
      with_env("WHATSAPP_PAID_SENDS" => "off") { submit_template }

      assert_equal 0, WhatsappSpend.where(phone_line: @line).sum(:cents)
    end
  end
end
