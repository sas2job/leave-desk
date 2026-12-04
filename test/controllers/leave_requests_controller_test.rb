require "test_helper"

class LeaveRequestsControllerTest < ActionDispatch::IntegrationTest
  test "rejects leave type identifier outside database range" do
    assert_no_difference("@employee.leave_requests.count") do
      post leave_requests_path, params: { leave_request: {
        leave_type_id: "9223372036854775808",
        starts_on: "2026-11-10", ends_on: "2026-11-12"
      } }
    end

    assert_response :unprocessable_entity
  end

  setup do
    @employee = create_user("employee@example.test")
    @other_employee = create_user("other@example.test")
    @leave_type = LeaveType.create!(name: "Annual leave", code: "TEST_ANNUAL")
    FederalCalendar.find_or_create_by!(year: 2026) do |calendar|
      calendar.legal_basis = "Test calendar"
      calendar.public_holidays = RussianFederalHoliday.fixed_dates_for(2026)
    end
    sign_in_as(@employee)
  end

  test "rootless JSON cannot create a full day from a partial day submission" do
    assert_no_difference("LeaveRequest.count") do
      post leave_requests_path, params: {
        leave_type_id: @leave_type.id, starts_on: "2026-11-10", ends_on: "2026-11-10",
        start_time: "13:00", end_time: "14:00", full_day: "0"
      }, as: :json
    end

    assert_response :bad_request
  end

  test "structured request fields are rejected before filtering or time defaults" do
    attributes = { leave_type_id: @leave_type.id, starts_on: "2026-11-10", ends_on: "2026-11-10" }

    %i[start_time end_time full_day starts_on ends_on leave_type_id employee_comment].each do |field|
      assert_no_difference("LeaveRequest.count") do
        post leave_requests_path, params: { leave_request: attributes.merge(field => { value: "13:00" }) }, as: :json
      end

      assert_response :bad_request
    end
  end

  test "date with a time suffix is rejected and preserved in the form" do
    assert_no_difference("LeaveRequest.count") do
      post leave_requests_path, params: { leave_request: {
        leave_type_id: @leave_type.id, starts_on: "2026-11-10T00:00", ends_on: "2026-11-10"
      } }
    end

    assert_response :unprocessable_entity
    assert_select "input[name='leave_request[starts_on]'][value='2026-11-10T00:00']"
  end

  test "missing dates return validation errors without creating a request" do
    %i[starts_on ends_on].each do |missing_date|
      attributes = {
        leave_type_id: @leave_type.id,
        starts_on: "2026-11-10",
        ends_on: "2026-11-12"
      }.except(missing_date)

      assert_no_difference("LeaveRequest.count") do
        post leave_requests_path, params: { leave_request: attributes }, as: :json
      end
      assert_response :unprocessable_entity
      assert response.parsed_body.fetch("errors").any?
    end
  end

  test "unknown request fields are rejected without creating a request" do
    assert_no_difference("LeaveRequest.count") do
      post leave_requests_path, params: { leave_request: {
        leave_type_id: @leave_type.id, starts_on: "2026-11-10", ends_on: "2026-11-12",
        unknown_field: "private-canary"
      } }, as: :json
    end
    assert_response :bad_request
    assert_no_match(/private-canary/, response.body)
  end

  test "form accepts 2000 Unicode comment characters and rejects one more" do
    comment = "🌿" * LeaveRequest::COMMENT_MAX_LENGTH
    assert_difference("LeaveRequest.count", 1) do
      post leave_requests_path, params: { leave_request: {
        leave_type_id: @leave_type.id, starts_on: "2026-11-10", ends_on: "2026-11-10",
        employee_comment: comment
      } }
    end
    assert_response :redirect
    assert_equal comment, LeaveRequest.last.events.created.first.comment

    assert_no_difference([ "LeaveRequest.count", "LeaveRequestEvent.count" ]) do
      post leave_requests_path, params: { leave_request: {
        leave_type_id: @leave_type.id, starts_on: "2026-11-20", ends_on: "2026-11-20",
        employee_comment: comment + "🌿"
      } }
    end
    assert_response :unprocessable_entity
    assert_select ".error-summary", /2000/
  end

  test "JSON comment length violation returns validation errors without partial records" do
    comment = "я" * LeaveRequest::COMMENT_MAX_LENGTH
    assert_difference("LeaveRequest.count", 1) do
      post leave_requests_path, params: { leave_request: {
        leave_type_id: @leave_type.id, starts_on: "2026-11-10", ends_on: "2026-11-10",
        employee_comment: comment
      } }, as: :json
    end
    assert_response :redirect

    assert_no_difference([ "LeaveRequest.count", "LeaveRequestEvent.count" ]) do
      post leave_requests_path, params: { leave_request: {
        leave_type_id: @leave_type.id, starts_on: "2026-11-20", ends_on: "2026-11-20",
        employee_comment: comment + "я"
      } }, as: :json
    end
    assert_response :unprocessable_entity
    assert_match(/2000/, response.parsed_body.fetch("errors").join)
  end

  test "oversized JSON body is rejected before parsing or persistence" do
    invalid_json = "x" * (RequestBodyLimit::MAX_BYTES + 1)
    assert_no_difference([ "LeaveRequest.count", "LeaveRequestEvent.count" ]) do
      post leave_requests_path, params: invalid_json,
        headers: { "CONTENT_TYPE" => "application/json", "ACCEPT" => "application/json" }
    end
    assert_response 413
  end

  test "JSON body at the byte limit reaches application parsing" do
    payload = { leave_request: {
      leave_type_id: @leave_type.id, starts_on: "2026-11-10", ends_on: "2026-11-10"
    } }.to_json
    payload = payload.ljust(RequestBodyLimit::MAX_BYTES)

    assert_difference("LeaveRequest.count", 1) do
      post leave_requests_path, params: payload,
        headers: { "CONTENT_TYPE" => "application/json", "ACCEPT" => "application/json" }
    end
    assert_response :redirect
  end

  test "new request form shows Russian date format and bounds the picker" do
    [ 2025, 2100 ].each do |year|
      travel_to Date.new(year, 6, 1) do
        sign_in_as(@employee)
        get new_leave_request_path

        assert_response :success
        assert_select "input#leave_request_full_day[type='checkbox'][checked]"
        assert_select "[data-workday-preset]", count: 0
        assert_select "[data-leave-planner]"
        %w[starts_on ends_on].each do |field|
          assert_select "input[type='text'][name='leave_request[#{field}]']" \
                        "[placeholder='ДД.ММ.ГГГГ'][pattern='[0-9]{2}[.][0-9]{2}[.][0-9]{4}']"
          assert_select "dialog[data-date-dialog][data-calendar-first-year='2025']" \
                        "[data-calendar-min='#{year}-06-01'][data-calendar-max='#{year}-12-31']", count: 2
        end
      end
    end
  end

  test "full day checkbox creates 28 calendar days excluding a public holiday" do
    @leave_type.update!(holiday_handling: :exclude_public_holidays)

    assert_difference("LeaveRequest.count", 1) do
      post leave_requests_path, params: { leave_request: {
        leave_type_id: @leave_type.id, starts_on: "01.11.2026", ends_on: "29.11.2026",
        start_time: "13:00", end_time: "14:00", full_day: "1"
      } }
    end

    request = LeaveRequest.last
    assert_equal "pending", request.status
    assert_equal 28, request.duration_in_days
    assert_equal 0, request.start_minute
    assert_equal LeaveRequest::MINUTES_PER_DAY, request.end_minute
  end

  test "planner receives configured public holidays" do
    FederalCalendar.find_by!(year: 2026).update!(legal_basis: "Test calendar",
      public_holidays: [ Date.new(2026, 11, 5) ])

    get new_leave_request_path

    assert_response :success
    assert_select "[data-leave-planner][data-public-holidays='2026-11-05']"
  end

  test "partial annual leave keeps exact times at range boundaries" do
    @leave_type.update!(holiday_handling: :exclude_public_holidays)

    assert_difference("LeaveRequest.count", 1) do
      post leave_requests_path, params: { leave_request: {
        leave_type_id: @leave_type.id, starts_on: "05.11.2026", ends_on: "07.11.2026",
        start_time: "13:00", end_time: "18:00"
      } }
    end

    request = LeaveRequest.last
    assert_equal "pending", request.status
    assert_equal 13 * 60, request.start_minute
    assert_equal 18 * 60, request.end_minute
    assert_equal 3180, request.duration_minutes
  end

  test "creates a request from day month year dates" do
    assert_difference("LeaveRequest.count", 1) do
      post leave_requests_path, params: { leave_request: {
        leave_type_id: @leave_type.id, starts_on: "10.11.2026", ends_on: "12.11.2026"
      } }
    end

    assert_redirected_to leave_requests_path
    assert_equal Date.new(2026, 11, 10), LeaveRequest.last.starts_on
    assert_equal Date.new(2026, 11, 12), LeaveRequest.last.ends_on
  end

  test "rejects an impossible day month year date and preserves the input" do
    assert_no_difference("LeaveRequest.count") do
      post leave_requests_path, params: { leave_request: {
        leave_type_id: @leave_type.id, starts_on: "31.02.2026", ends_on: "12.11.2026"
      } }
    end

    assert_response :unprocessable_entity
    assert_select "input[name='leave_request[starts_on]'][value='31.02.2026']"
  end

  test "accepts a sick leave notification for a past date" do
    sick = LeaveType.find_or_create_by!(code: "SICK") { |type| type.name = "Sick leave" }

    travel_to Date.new(2026, 10, 28) do
      assert_difference("LeaveRequest.count", 1) do
        post leave_requests_path, params: { leave_request: {
          leave_type_id: sick.id, starts_on: "03.01.2026", ends_on: "04.01.2026"
        } }
      end

      assert_response :redirect
    end
  end

  test "rejects numeric JSON request fields without creating a request" do
    attributes = { leave_type_id: @leave_type.id, starts_on: "2026-11-10",
      ends_on: "2026-11-12", start_part: "morning", end_part: "afternoon",
      employee_comment: "Comment" }

    %i[starts_on ends_on start_part end_part employee_comment].each do |field|
      assert_no_difference("LeaveRequest.count") do
        post leave_requests_path, params: { leave_request: attributes.merge(field => 123) }, as: :json
      end
      assert_response :bad_request
    end
  end

  test "rejects malformed leave type identifiers without creating a request" do
    [ true, 1.5, "1.5" ].each do |identifier|
      assert_no_difference("LeaveRequest.count") do
        post leave_requests_path, params: { leave_request: {
          leave_type_id: identifier, starts_on: "2026-11-10", ends_on: "2026-11-12"
        } }, as: :json
      end
      assert_response :bad_request
    end
  end

  test "lists only current user requests" do
    FederalCalendar.find_by!(year: 2026).destroy!
    own_request = create_request(@employee)
    other_request = create_request(@other_employee,
      starts_on: Date.new(2026, 12, 1))

    get leave_requests_path

    assert_response :success
    assert_select "body", text: /01\.11\.2026/
    assert_select "summary", text: "История заявки"
    assert_select "strong", text: "Заявка создана"
    assert_select "body", text: /\d{2} [а-яё.]+ \d{2}:\d{2}/i
    assert_no_match(/\d{2} [A-Z][a-z]{2} \d{2}:\d{2}/, response.body)
    assert_select "##{dom_id(own_request)}"
    assert_select "##{dom_id(own_request)}", text: /Календарь года ещё не подтверждён/
    assert_select "##{dom_id(other_request)}", count: 0
    assert_no_match(/01\.12\.2026/, response.body)
  end

  test "creates request for current user" do
    assert_difference("@employee.leave_requests.count", 1) do
      post leave_requests_path, params: {
        leave_request: {
          leave_type_id: @leave_type.id,
          starts_on: "2026-11-10",
          ends_on: "2026-11-12",
          employee_comment: "Family plans"
        }
      }
    end

    assert_redirected_to leave_requests_path
    assert_equal @employee, LeaveRequest.order(:id).last.employee
  end

  test "cannot submit an employee identifier with a leave request" do
    assert_no_difference("LeaveRequest.count") do
      post leave_requests_path, params: { leave_request: {
        employee_id: @other_employee.id, leave_type_id: @leave_type.id,
        starts_on: "2026-11-10", ends_on: "2026-11-12"
      } }
    end
    assert_response :bad_request
  end

  test "rejects non-finite dates without a server error" do
    assert_no_difference("@employee.leave_requests.count") do
      post leave_requests_path, params: { leave_request: {
        leave_type_id: @leave_type.id, starts_on: "infinity", ends_on: "infinity"
      } }
    end

    assert_response :unprocessable_entity
    assert_select ".error-summary", text: /01\.01\.2000/
  end

  test "does not create overlapping request" do
    existing = create_request(@employee)

    assert_no_difference("@employee.leave_requests.count") do
      post leave_requests_path, params: {
        leave_request: {
          leave_type_id: @leave_type.id,
          starts_on: "2026-11-02",
          ends_on: "2026-11-04"
        }
      }
    end

    assert_response :unprocessable_entity
    assert_select ".error-summary", text: /заявкой №#{existing.id}/
    assert_select ".error-summary", text: /Annual leave/
    assert_select ".error-summary", text: /01\.11\.2026 с утра — 02\.11\.2026 до конца дня/
  end

  test "overlap error names the precise conflicting request" do
    existing = LeaveRequest.create!(employee: @employee, leave_type: @leave_type,
      starts_on: Date.new(2026, 11, 10), ends_on: Date.new(2026, 11, 10),
      start_time: "09:00", end_time: "10:00")

    assert_no_difference("LeaveRequest.count") do
      post leave_requests_path, params: { leave_request: {
        leave_type_id: @leave_type.id, starts_on: "10.11.2026", ends_on: "10.11.2026",
        start_time: "09:30", end_time: "10:30"
      } }
    end

    assert_response :unprocessable_entity
    assert_select ".error-summary", text: /заявкой №#{existing.id} «Annual leave»/
    assert_select ".error-summary", text: /на рассмотрении/
    assert_select ".error-summary", text: /10\.11\.2026 09:00 — 10\.11\.2026 10:00/
  end

  test "cancels own request" do
    manager = create_user("manager@example.test")
    manager.update!(role: :manager)
    @employee.update!(manager:)
    leave_request = create_request(@employee)

    delete leave_request_path(leave_request)

    assert_redirected_to leave_requests_path
    assert_predicate leave_request.reload, :cancelled?
    assert_equal "cancelled", manager.notifications.last.leave_request_event.event_type
  end

  test "shows date order validation in Russian without English field name" do
    post leave_requests_path, params: {
      leave_request: {
        leave_type_id: @leave_type.id,
        starts_on: "2026-11-14",
        ends_on: "2026-11-13"
      }
    }

    assert_response :unprocessable_entity
    assert_select ".error-summary", text: /Дата окончания не может быть раньше даты начала/
    assert_select ".error-summary", text: /Ends on/, count: 0
  end

  test "shows required leave type and invalid times in Russian" do
    post leave_requests_path, params: { leave_request: {
      leave_type_id: "", starts_on: "2026-11-10", ends_on: "2026-11-12",
      start_time: "25:00", end_time: "12:99"
    } }

    assert_response :unprocessable_entity
    assert_select ".error-summary li", text: "Вид отсутствия: обязательное поле"
    assert_select ".error-summary li", text: "Время начала: укажите в формате ЧЧ:ММ"
    assert_select ".error-summary li", text: "Время окончания: укажите в формате ЧЧ:ММ"
    assert_select ".error-summary", text: /Translation missing/, count: 0
  end

  test "shows an invalid cancellation in Russian" do
    leave_request = create_request(@employee)
    delete leave_request_path(leave_request)

    delete leave_request_path(leave_request)

    assert_redirected_to leave_requests_path
    follow_redirect!
    assert_select ".flash--alert", text: "Отменить можно только заявку на рассмотрении или одобренную заявку"
  end

  test "cannot cancel another user request" do
    leave_request = create_request(@other_employee)

    assert_no_difference([ "LeaveRequestEvent.count", "Notification.count" ]) do
      delete leave_request_path(leave_request)
    end

    assert_response :not_found
    assert_predicate leave_request.reload, :pending?
  end

  test "creates a request with exact times shown in the history" do
    assert_difference("LeaveRequest.count", 1) do
      post leave_requests_path, params: { leave_request: {
        leave_type_id: @leave_type.id, starts_on: "10.11.2026", ends_on: "10.11.2026",
        start_time: "09:15", end_time: "11:45"
      } }
    end

    request = LeaveRequest.order(:id).last
    assert_equal 150, request.duration_minutes
    follow_redirect!
    assert_select ".meta-value", text: /09:15/
    assert_select ".meta-value", text: /11:45/
    assert_select ".meta-value", text: /2 ч 30 мин/
  end

  private

  def create_user(email_address)
    User.create!(name: "Example User", email_address:, password: "test-password")
  end

  def create_request(employee, starts_on: Date.new(2026, 11, 1))
    LeaveRequest.create!(employee:, leave_type: @leave_type,
      starts_on:, ends_on: starts_on + 1.day)
  end
end
