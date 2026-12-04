class LoginRateLimiter
  WINDOW = 3.minutes
  ACCOUNT_LIMIT = 10
  IP_LIMIT = 100

  def initialize(ip_address:, email_address:)
    @limits = { digest_key("ip", ip_address.to_s) => IP_LIMIT }
    normalized_email = email_address&.strip&.downcase
    @limits[digest_key("account", normalized_email)] = ACCOUNT_LIMIT if normalized_email.present?
  end

  def attempt
    LoginFailureCounter.transaction do
      lock_counters
      counters = LoginFailureCounter.where(id: @limits.keys).where("expires_at > ?", Time.current).index_by(&:id)

      if @limits.any? { |key, limit| counters[key] && counters[key].failure_count >= limit }
        :blocked
      elsif yield
        :authenticated
      else
        record_failure(counters)
        :failed
      end
    end
  end

  private

  def lock_counters
    integer_type = ActiveRecord::Type::Integer.new(limit: 8)
    lock_ids = @limits.keys.map { |digest| digest[0, 16].to_i(16) - (1 << 63) }
    LoginFailureCounter.with_connection do |connection|
      lock_ids.uniq.sort.each do |lock_id|
        bind = ActiveRecord::Relation::QueryAttribute.new("lock_id", lock_id, integer_type)
        connection.exec_query(
          "SELECT 1 FROM (SELECT pg_advisory_xact_lock($1::bigint)) AS lock",
          "Login limit lock", [ bind ]
        )
      end
    end
  end

  def record_failure(counters)
    now = Time.current
    rows = @limits.keys.map do |key|
      counter = counters[key]
      if counter && counter.expires_at > now
        { id: key, failure_count: counter.failure_count + 1, expires_at: counter.expires_at }
      else
        { id: key, failure_count: 1, expires_at: now + WINDOW }
      end
    end
    LoginFailureCounter.upsert_all(rows, unique_by: :id, returning: false)
  end

  def digest_key(kind, value)
    OpenSSL::HMAC.hexdigest("SHA256", Rails.application.secret_key_base, "#{kind}:#{value}")
  end
end
