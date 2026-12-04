class CorrectBirthdayUsedTimeZones < ActiveRecord::Migration[8.1]
  def up
    conflicts = select_value(<<~SQL).to_i
      WITH qualifying AS (
        SELECT requests.employee_id, EXTRACT(YEAR FROM requests.starts_on)::integer AS claim_year
        FROM leave_requests requests
        JOIN leave_types types ON types.id = requests.leave_type_id
        JOIN users employees ON employees.id = requests.employee_id
        WHERE types.code = 'BIRTHDAY'
          AND (
            requests.status IN (0, 1)
            OR (
              requests.status = 3
              AND EXISTS (
                SELECT 1 FROM leave_request_events events
                WHERE events.leave_request_id = requests.id
                  AND events.event_type = 3
                  AND events.from_status = 1
                  AND requests.starts_on <=
                    ((events.occurred_at AT TIME ZONE 'UTC') AT TIME ZONE employees.time_zone)::date
              )
            )
          )
      )
      SELECT COUNT(*) FROM (
        SELECT employee_id, claim_year
        FROM qualifying
        GROUP BY employee_id, claim_year
        HAVING COUNT(*) > 1
      ) duplicate_claims
    SQL

    if conflicts.positive?
      raise ActiveRecord::MigrationError,
        "Birthday claims conflict for #{conflicts} employee-years; review them before correcting time zones"
    end

    execute <<~SQL
      UPDATE leave_requests requests
      SET birthday_used = EXISTS (
        SELECT 1 FROM leave_request_events events
        WHERE events.leave_request_id = requests.id
          AND events.event_type = 3
          AND events.from_status = 1
          AND requests.starts_on <=
            ((events.occurred_at AT TIME ZONE 'UTC') AT TIME ZONE employees.time_zone)::date
      )
      FROM leave_types types, users employees
      WHERE requests.leave_type_id = types.id
        AND types.code = 'BIRTHDAY'
        AND employees.id = requests.employee_id
        AND requests.status = 3
    SQL
  end

  def down
    raise ActiveRecord::IrreversibleMigration,
      "Corrected birthday-use history must not be reverted"
  end
end
