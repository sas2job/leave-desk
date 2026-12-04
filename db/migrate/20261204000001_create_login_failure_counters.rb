class CreateLoginFailureCounters < ActiveRecord::Migration[8.1]
  def change
    create_table :login_failure_counters, id: :string, limit: 64 do |t|
      t.integer :failure_count, null: false
      t.datetime :expires_at, null: false

      t.index :expires_at
      t.check_constraint "failure_count > 0", name: "login_failure_counters_positive_count"
    end
  end
end
