require "test_helper"

class ConversationsHelperTest < ActionView::TestCase
  include ConversationsHelper

  def test_last_message_extract_for
    empty_convo = create(:conversation)
    convo_with_message = create(:conversation)
    message = create(:inbound_message, content: "0123456789" * 15)
    convo_with_message.messages << message

    assert_equal(last_message_extract_for(empty_convo), "")
    assert_equal(last_message_extract_for(convo_with_message), "0123456789" * 11 + "...")
  end

  def test_last_message_class_for
    empty_convo = create(:conversation)

    last_outbound = create(:conversation)
    outbound_message = create(:outbound_message)
    last_outbound.messages << outbound_message

    last_inbound = create(:conversation)
    inbound_message = create(:inbound_message)
    last_inbound.messages << inbound_message

    assert_equal(last_message_class_for(empty_convo), "Conversation__sub--empty")
    assert_equal(last_message_class_for(last_outbound), "Conversation__sub--outbound")
    assert_equal(last_message_class_for(last_inbound), "Conversation__sub--inbound")
  end

  def whatsapp_conversation(sent_at:, direction: :inbound)
    conversation = create(:conversation)
    attributes = { conversation:, channel: :whatsapp, provider_info: { "timestamp" => sent_at.iso8601 } }
    if direction == :inbound
      create(:inbound_message, sender: conversation.contact, **attributes)
    else
      create(:outbound_message, **attributes)
    end
    conversation.reload
  end

  def test_whatsapp_reply_cue_for_says_until_when_to_answer
    now = Time.zone.local(2026, 11, 30, 13, 0)
    yesterday = whatsapp_conversation(sent_at: Time.zone.local(2026, 11, 29, 14, 5))
    today = whatsapp_conversation(sent_at: Time.zone.local(2026, 11, 30, 9, 41))

    assert_includes whatsapp_reply_cue_for(yesterday, now:), "Fenêtre de discussion ouverte jusqu’à aujourd’hui à 14\u202fh\u202f05"
    assert_includes whatsapp_reply_cue_for(today, now:), "Fenêtre de discussion ouverte jusqu’à demain à 9\u202fh\u202f41"
  end

  def test_window_end_words_drops_zero_minutes_and_names_days_beyond_tomorrow
    now = Time.zone.local(2026, 12, 4, 13, 0)

    assert_equal "aujourd’hui à 16\u202fh", window_end_words(Time.zone.local(2026, 12, 4, 16, 0), now)
    assert_equal "demain à 16\u202fh\u202f30", window_end_words(Time.zone.local(2026, 12, 5, 16, 30), now)
    assert_equal "lundi 7 décembre à 9\u202fh", window_end_words(Time.zone.local(2026, 12, 7, 9, 0), now)
    assert_equal "demain à 0\u202fh\u202f05", window_end_words(Time.utc(2026, 12, 4, 23, 5), now), "in Europe/Paris"
  end

  def test_whatsapp_reply_cue_for_counts_from_metas_time_not_ours
    late_retry = whatsapp_conversation(sent_at: 25.hours.ago)

    assert_nil whatsapp_reply_cue_for(late_retry)
  end

  def test_whatsapp_reply_cue_for_only_while_the_person_has_the_last_word_on_whatsapp
    answered = whatsapp_conversation(sent_at: 1.hour.ago, direction: :outbound)
    sms = create(:conversation)
    create(:inbound_message, sender: sms.contact, conversation: sms)

    assert_nil whatsapp_reply_cue_for(answered)
    assert_nil whatsapp_reply_cue_for(sms.reload)
    assert_nil whatsapp_reply_cue_for(create(:conversation))
  end
end
