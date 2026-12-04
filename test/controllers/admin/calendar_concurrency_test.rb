require "test_helper"
require "stringio"
require "timeout"

module Admin
  class CalendarConcurrencyTest < ActionDispatch::IntegrationTest
    self.use_transactional_tests = false

    setup do
      @administrator = User.create!(name: "Calendar Administrator", email_address: "calendar-race@example.test",
        password: "test-password", role: :administrator)
    end

    teardown do
      @calendar&.destroy!
      @region&.destroy!
      @administrator&.destroy!
    end

    test "federal edits validate transfers against holidays saved by the preceding edit" do
      @calendar = FederalCalendar.create!(year: 2041, legal_basis: "Initial",
        public_holidays: [ Date.new(2041, 1, 1) ])
      client = signed_in_client
      holiday = Date.new(2041, 1, 2)

      with_waiting_calendar_edit(-> { @calendar.update!(public_holidays: [ holiday ]) }) do
        client.patch admin_federal_calendar_path(@calendar), params: { federal_calendar: {
          transfers_input: "2041-01-03 -> 2041-01-02"
        } }
      end

      assert_equal 422, client.response.status
      assert_equal [ holiday ], @calendar.reload.public_holidays
      assert_empty @calendar.transfers
    end

    test "regional edits validate extra days off against holidays saved by the preceding edit" do
      @region = Region.create!(code: "RU-XQ", name: "Calendar test region")
      @calendar = RegionalCalendar.create!(region: @region, year: 2041, legal_basis: "Initial")
      client = signed_in_client
      holiday = Date.new(2041, 1, 2)

      with_waiting_calendar_edit(-> { @calendar.update!(public_holidays: [ holiday ]) }) do
        client.patch admin_regional_calendar_path(@calendar), params: { regional_calendar: {
          additional_days_off_input: "2041-01-02"
        } }
      end

      assert_equal 422, client.response.status
      assert_equal [ holiday ], @calendar.reload.public_holidays
      assert_empty @calendar.additional_days_off
    end

    test "replacement import waits for the year before locking the calendar row" do
      @calendar = FederalCalendar.create!(year: 2041, legal_basis: "Initial",
        public_holidays: [ Date.new(2041, 1, 1) ])
      replacement = StringIO.new({ year: 2041, legal_basis: "Replacement",
        public_holidays: [ "2041-01-02" ], transfers: [] }.to_json)

      lock_row = -> { assert_equal @calendar.id, FederalCalendar.lock("FOR UPDATE NOWAIT").find(@calendar.id).id }
      with_waiting_calendar_edit(lock_row) do
        FederalCalendarImporter.call(replacement, replace: true)
      end

      assert_equal "Replacement", @calendar.reload.legal_basis
    end

    test "database refuses conflicting federal date categories" do
      @calendar = FederalCalendar.create!(year: 2041, legal_basis: "Initial",
        public_holidays: [ Date.new(2041, 1, 1) ])

      error = assert_raises(ActiveRecord::StatementInvalid) do
        @calendar.update_columns(transfers: [ { "from" => "2041-01-03", "to" => "2041-01-01" } ])
      end

      assert_instance_of PG::CheckViolation, error.cause
      assert_empty @calendar.reload.transfers
    end

    test "database refuses conflicting regional date categories" do
      @region = Region.create!(code: "RU-XQ", name: "Calendar test region")
      holiday = Date.new(2041, 1, 1)
      @calendar = RegionalCalendar.create!(region: @region, year: 2041, legal_basis: "Initial", public_holidays: [ holiday ])

      error = assert_raises(ActiveRecord::StatementInvalid) do
        @calendar.update_columns(additional_days_off: [ holiday ])
      end

      assert_instance_of PG::CheckViolation, error.cause
      assert_empty @calendar.reload.additional_days_off
    end

    private

    def signed_in_client
      open_session do |client|
        client.post session_path, params: { email_address: @administrator.email_address, password: "test-password" }
        assert_equal 302, client.response.status
      end
    end

    def with_waiting_calendar_edit(first_edit, &waiting_edit)
      waiting_thread = nil
      FederalCalendar.with_year_lock(@calendar.year) do
        waiting_thread = Thread.new(&waiting_edit)
        Timeout.timeout(5) do
          ApplicationRecord.uncached do
            connection = ApplicationRecord.lease_connection
            until connection.select_value(<<~SQL, "Calendar lock wait")
              SELECT EXISTS (SELECT 1 FROM pg_locks
                             WHERE locktype = 'advisory' AND objsubid = 2 AND objid = #{Integer(@calendar.year)}
                               AND classid = #{FederalCalendar::YEAR_LOCK_NAMESPACE} AND NOT granted
                               AND database = (SELECT oid FROM pg_database WHERE datname = current_database()))
            SQL
              sleep 0.01
            end
          end
        end
        first_edit.call
      end
      Timeout.timeout(5) { waiting_thread.value }
    ensure
      waiting_thread&.join(5)
    end
  end
end
