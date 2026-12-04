require "test_helper"
require Rails.root.join("db/migrate/20261204000003_correct_birthday_used_time_zones")

class BirthdayUseTimeZoneBackfillTest < ActiveSupport::TestCase
  setup do
    @employee = User.create!(name: "Birthday Employee", email_address: "birthday-time-zone@example.test",
      password: "test-password", city: "Москва")
    @leave_type = LeaveType.find_or_create_by!(code: "BIRTHDAY") do |leave_type|
      leave_type.name = "Birthday"
      leave_type.holiday_handling = :include_public_holidays
    end
  end

  test "uses the employee local date and is repeatable" do
    used = create_request(starts_on: Date.new(2026, 10, 14),
      cancelled_at: Time.utc(2026, 10, 13, 22, 30))
    not_used = create_request(starts_on: Date.new(2026, 10, 20),
      cancelled_at: Time.utc(2026, 10, 19, 20, 30))

    migration = CorrectBirthdayUsedTimeZones.new
    migration.up
    migration.up

    assert_predicate used.reload, :birthday_used?
    assert_not not_used.reload.birthday_used?
  end

  test "refuses conflicting claims before changing any flag" do
    used = create_request(starts_on: Date.new(2026, 10, 14),
      cancelled_at: Time.utc(2026, 10, 13, 22, 30))
    create_request(starts_on: Date.new(2026, 10, 15), status: :pending)

    assert_raises(ActiveRecord::MigrationError) { CorrectBirthdayUsedTimeZones.new.up }
    assert_not used.reload.birthday_used?
  end

  private

  def create_request(starts_on:, cancelled_at: nil, status: :cancelled)
    now = Time.current
    LeaveRequest.insert_all!([ {
      employee_id: @employee.id, leave_type_id: @leave_type.id,
      starts_on:, ends_on: starts_on, status: LeaveRequest.statuses.fetch(status.to_s),
      legal_kind: 4, birthday_claim_year: starts_on.year, birthday_used: false,
      start_minute: 0, end_minute: 1440, duration_minutes: 1440,
      duration_half_days: nil, start_part: 0, end_part: 1,
      created_at: now, updated_at: now
    } ])
    request = LeaveRequest.find_by!(employee: @employee, starts_on:)
    return request unless cancelled_at

    LeaveRequestEvent.insert_all!([ {
      leave_request_id: request.id, actor_id: @employee.id,
      event_type: LeaveRequestEvent.event_types.fetch("cancelled"),
      from_status: LeaveRequest.statuses.fetch("approved"),
      to_status: LeaveRequest.statuses.fetch("cancelled"), occurred_at: cancelled_at
    } ])
    request
  end
end
