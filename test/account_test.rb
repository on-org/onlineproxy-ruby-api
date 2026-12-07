# frozen_string_literal: true

require "test_helper"

# `client.account` through a fake transport with the captures as answers.
class AccountTest < Minitest::Test
  include ClientHelpers

  def test_payment_amounts_are_numbers_bonus_may_be_nil
    client, t = fake_client([{ json: fixture("get_api_v1_user_payment_200") }])
    balances = client.account.payment
    assert_equal [97.5, 2.5, 0], balances["payment"].values_at("balance", "spent", "income_usd")
    assert_nil balances["bonus"]
    assert_equal "v1/user/payment", t.last.path
  end

  def test_check_balance_sends_price_and_count
    client, t = fake_client([{ json: fixture("get_api_v1_user_payment_check-balance_200") },
                             { status: 422, json: fixture("get_api_v1_user_payment_check-balance_422") }])
    result = client.account.check_balance("1.00", 1)
    assert_equal [true, "0.00", "96.50"], result.values_at("enough", "lack", "balance_left")
    assert_equal "v1/user/payment/check-balance", t.calls[0].path
    assert_equal [["price", "1.00"], %w[count 1]], t.calls[0].query
    error = assert_raises(OnlineProxy::ValidationError) { client.account.check_balance("", 0) }
    assert_equal ["The count field is required."], error.errors["count"]
  end

  def test_periods_unwrapped
    client, t = fake_client([{ json: fixture("get_api_v1_config_periods_200") }])
    assert_equal [1, 7, 14], client.account.periods
    assert_equal "v1/config/periods", t.last.path
  end

  def test_fee_percent_a_number_min_a_string
    client, t = fake_client([{ json: fixture("get_api_v1_config_fee_200") }])
    assert_equal({ "percent" => 30, "min" => "0.30" }, client.account.fee)
    assert_equal "v1/config/fee", t.last.path
  end
end
