require_relative "whatsapp_sends"

# Received WhatsApp files without Meta: a client whose media lookup and
# download answer as told.
module WhatsappMedia::TestHelpers
  include WhatsappSends

  def media_fixture(name) = Rails.root.join("test/fixtures/files/media", name)

  class FakeMediaClient
    attr_reader :lookups, :downloads

    # `info`: a WhatsappClient::Media, or a symbol (:ok, :gone, :error).
    # `bytes`: what the download writes, or a symbol it returns instead.
    def initialize(info: :ok, bytes: "", file_size: nil, sha256: nil)
      @info = info
      @bytes = bytes
      @file_size = file_size
      @sha256 = sha256
      @lookups = []
      @downloads = []
    end

    def media_info(media_id)
      @lookups << media_id
      return @info if @info.is_a?(WhatsappClient::Media)
      return WhatsappClient::Media.new(outcome: @info, error: "HTTP 500") unless @info == :ok

      WhatsappClient::Media.new(outcome: :ok, url: "https://lookaside.fbsbx.com/whatsapp_business/attachments/?mid=#{media_id}",
        file_size: @file_size || @bytes.to_s.bytesize,
        sha256: @sha256 || (Digest::SHA256.hexdigest(@bytes) if @bytes.is_a?(String)))
    end

    def download_media(url, io, max_bytes:)
      @downloads << url
      return @bytes if @bytes.is_a?(Symbol) || @bytes.is_a?(String) && @bytes.start_with?("HTTP")
      return :too_big if @bytes.bytesize > max_bytes

      io.write(@bytes)
      :ok
    end
  end

  # A person's photo (or voice note, or PDF), received and waiting for its file.
  def received_media(type = :message_image, wamid: "wamid.#{SecureRandom.hex(6)}", **vars)
    @line ||= whatsapp_line
    team = Team.find_by(phone_line: @line) || create(:team, phone_line: @line)
    contact = Contact.find_by(phone: "+33639980041") || create(:contact, team:, phone: "+33639980041")
    contact.find_or_create_conversation!
    receive_whatsapp(type, wamid:, **vars)
    Message.find_by!(provider_message_id: wamid)
  end
end
