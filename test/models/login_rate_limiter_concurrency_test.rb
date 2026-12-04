require "test_helper"
require "timeout"

class LoginRateLimiterConcurrencyTest < ActiveSupport::TestCase
  self.use_transactional_tests = false

  teardown { LoginFailureCounter.delete_all }

  test "concurrent first failures count on both limits" do
    first = limiter("192.0.2.1", "employee@example.test")
    second = limiter("192.0.2.1", "employee@example.test")

    assert_equal [ :failed, :failed ], overlap_attempts(first, second) { false }
    assert_equal [ 2, 2 ], LoginFailureCounter.pluck(:failure_count)
  end

  test "concurrent attempts from different IPs stop at the account limit" do
    first = limiter("192.0.2.1", "employee@example.test")
    second = limiter("192.0.2.2", "employee@example.test")
    (LoginRateLimiter::ACCOUNT_LIMIT - 1).times { assert_equal :failed, first.attempt { false } }

    results = overlap_attempts(first, second) { flunk "blocked attempt authenticated" }

    assert_equal [ :failed, :blocked ], results
  end

  test "concurrent attempts for different accounts stop at the IP limit" do
    ip_address = "192.0.2.1"
    (LoginRateLimiter::IP_LIMIT - 1).times do |index|
      assert_equal :failed, limiter(ip_address, "employee#{index}@example.test").attempt { false }
    end
    first = limiter(ip_address, "employee-first@example.test")
    second = limiter(ip_address, "employee-second@example.test")

    results = overlap_attempts(first, second) { flunk "blocked attempt authenticated" }

    assert_equal [ :failed, :blocked ], results
  end

  private

  def limiter(ip_address, email_address)
    LoginRateLimiter.new(ip_address:, email_address:)
  end

  def overlap_attempts(first, second, &second_authentication)
    entered_first = Queue.new
    entered_second = Queue.new
    release_first = Queue.new
    first_thread = Thread.new do
      first.attempt do
        entered_first << true
        release_first.pop
        false
      end
    end
    Timeout.timeout(5) { entered_first.pop }
    second_thread = Thread.new do
      entered_second << true
      second.attempt(&second_authentication)
    end
    Timeout.timeout(5) { entered_second.pop }
    assert_nil second_thread.join(0.1), "attempts with a shared limit must wait for the pending result"

    release_first << true
    Timeout.timeout(5) { [ first_thread.value, second_thread.value ] }
  ensure
    release_first << true
    first_thread&.join(5)
    second_thread&.join(5)
  end
end
