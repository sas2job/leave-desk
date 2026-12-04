require "test_helper"

class LoginRateLimiterTest < ActiveSupport::TestCase
  test "account failures from different IPs share one limit" do
    LoginRateLimiter::ACCOUNT_LIMIT.times do |index|
      assert_equal :failed, limiter("192.0.2.#{index}", " Employee@Example.Test ").attempt { false }
    end

    assert_equal :blocked, limiter("198.51.100.1", "employee@example.test").attempt { flunk "blocked attempt authenticated" }
    assert_equal :authenticated, limiter("198.51.100.1", "other@example.test").attempt { true }
  end

  test "failures across accounts share an IP limit" do
    LoginRateLimiter::IP_LIMIT.times do |index|
      assert_equal :failed, limiter("192.0.2.1", "employee#{index}@example.test").attempt { false }
    end

    assert_equal :blocked, limiter("192.0.2.1", "new@example.test").attempt { flunk "blocked attempt authenticated" }
    assert_equal :authenticated, limiter("192.0.2.2", "new@example.test").attempt { true }
  end

  test "failure counters expire on the first failure's window without successful logins consuming quota" do
    current = limiter("192.0.2.1", "employee@example.test")
    assert_equal :failed, current.attempt { false }
    travel 2.minutes
    assert_no_changes -> { LoginFailureCounter.order(:id).pluck(:failure_count, :expires_at) } do
      assert_equal :authenticated, current.attempt { true }
    end

    (LoginRateLimiter::ACCOUNT_LIMIT - 1).times { assert_equal :failed, current.attempt { false } }
    assert_equal :blocked, current.attempt { flunk "blocked attempt authenticated" }
    travel 1.minute
    assert_equal :failed, current.attempt { false }
    assert_equal [ 1, 1 ], LoginFailureCounter.pluck(:failure_count)
  end

  test "counter identifiers do not contain IP addresses or email addresses" do
    assert_equal :failed, limiter("192.0.2.1", "employee@example.test").attempt { false }
    assert_equal 2, LoginFailureCounter.count
    LoginFailureCounter.pluck(:id).each do |key|
      assert_match(/\A[0-9a-f]{64}\z/, key)
    end
  end

  test "cleanup removes expired counters and preserves current limits" do
    assert_equal :failed, limiter("192.0.2.1", "expired@example.test").attempt { false }
    travel LoginRateLimiter::WINDOW
    current = limiter("192.0.2.2", "current@example.test")
    assert_equal :failed, current.attempt { false }

    assert_difference("LoginFailureCounter.count", -2) { LoginFailureCounter.prune_expired! }
    (LoginRateLimiter::ACCOUNT_LIMIT - 1).times { assert_equal :failed, current.attempt { false } }
    assert_equal :blocked, current.attempt { flunk "blocked attempt authenticated" }
  end

  private

  def limiter(ip_address, email_address)
    LoginRateLimiter.new(ip_address:, email_address:)
  end
end
