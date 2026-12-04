class LoginFailureCounter < ApplicationRecord
  def self.prune_expired!(now: Time.current)
    where(expires_at: ..now).in_batches(&:delete_all)
  end
end
