require "test_helper"

class Gateway::V1::LoopbacksControllerTest < ActionDispatch::IntegrationTest
  setup do
    @gateway, @token = SmsGateway.provision!(name: "raspi-test")
    @line = create(:gateway_phone_line, sms_gateway: @gateway, loopback_enabled: true)
    @code = @line.request_loopback!
  end

  def auth_header
    { "Authorization" => "Bearer #{@token}" }
  end

  test "should confirm the loopback the line was asked for" do
    post gateway_v1_loopbacks_path, params: { phone: @line.phone, code: @code }, headers: auth_header

    assert_response :ok
    assert @line.reload.loopback_confirmed_at.present?
  end

  test "should refuse an old or unknown code" do
    post gateway_v1_loopbacks_path, params: { phone: @line.phone, code: "nope" }, headers: auth_header

    assert_response :unprocessable_entity
    assert_nil @line.reload.loopback_confirmed_at
  end

  test "should not confirm another gateway's line" do
    other = create(:gateway_phone_line, loopback_enabled: true)
    code = other.request_loopback!

    post gateway_v1_loopbacks_path, params: { phone: other.phone, code: }, headers: auth_header

    assert_response :not_found
  end

  test "should refuse requests without a token" do
    post gateway_v1_loopbacks_path, params: { phone: @line.phone, code: @code }

    assert_response :unauthorized
  end
end
