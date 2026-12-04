require "test_helper"

module Admin
  class UsersControllerTest < ActionDispatch::IntegrationTest
    test "database email conflicts return form errors for create and update" do
      sign_in_as(@administrator)
      address = "concurrent-insert@example.test"
      existing_address = @manager.email_address
      concurrent_conflict = proc do |user|
        user.email_address = existing_address if user.email_address == address
      end
      User.set_callback(:save, :before, concurrent_conflict)

      assert_no_difference("User.count") do
        post admin_users_path, params: { user: { name: "Employee", email_address: address,
          password: "test-password", role: "employee", active: "1" } }
        assert_response :unprocessable_entity
        assert_select ".error-summary li", text: /уже используется/

        patch admin_user_path(@employee), params: { user: { email_address: address } }
        assert_response :unprocessable_entity
        assert_select ".error-summary li", text: /уже используется/
      end
      assert_equal "employee@example.test", @employee.reload.email_address
    ensure
      User.skip_callback(:save, :before, concurrent_conflict) if concurrent_conflict
    end
    test "rootless JSON cannot apply a name change while dropping a password change" do
      sign_in_as(@administrator)
      original_name = @employee.name
      original_password_digest = @employee.password_digest

      patch admin_user_path(@employee), params: {
        name: "Updated name", password: "changed-password", password_confirmation: "changed-password"
      }, as: :json

      assert_response :bad_request
      assert_equal original_name, @employee.reload.name
      assert_equal original_password_digest, @employee.password_digest
    end

    test "structured active and entitlement fields reject the entire update" do
      sign_in_as(@administrator)
      original_name = @employee.name

      %i[active extended_annual_leave annual_base_days annual_additional_days annual_leave_basis].each do |field|
        patch admin_user_path(@employee), params: { user: { name: "Updated name", field => [ "1" ] } }, as: :json

        assert_response :bad_request
        assert_equal original_name, @employee.reload.name
      end
    end

  test "rejects manager identifier outside database range" do
    sign_in_as(@administrator)

    patch admin_user_path(@employee), params: { user: {
      name: @employee.name, email_address: @employee.email_address,
      role: "employee", manager_id: "9223372036854775808", active: true
    } }

    assert_response :unprocessable_entity
    assert_nil @employee.reload.manager_id
  end

    setup do
      @administrator = create_user("admin@example.test", role: :administrator)
      @employee = create_user("employee@example.test")
      @manager = create_user("manager@example.test", role: :manager)
    end

    test "rejects numeric JSON employee fields without creating a user" do
      sign_in_as(@administrator)
      attributes = { name: "New Employee", email_address: "new@example.test",
        password: "new-password", password_confirmation: "new-password",
        role: "employee", active: true }

      %i[name email_address password password_confirmation role].each do |field|
        assert_no_difference("User.count") do
          post admin_users_path, params: { user: attributes.merge(field => 123) }, as: :json
        end
        assert_response :bad_request
      end
    end

    test "rejects numeric JSON employee update without changing data" do
      sign_in_as(@administrator)

      patch admin_user_path(@employee), params: { user: { email_address: 123 } }, as: :json

      assert_response :bad_request
      assert_equal "employee@example.test", @employee.reload.email_address
    end

    test "rejects malformed manager identifiers without changing data" do
      sign_in_as(@administrator)

      [ true, 1.5, "1.5" ].each do |identifier|
        patch admin_user_path(@employee), params: { user: { manager_id: identifier } }, as: :json

        assert_response :bad_request
        assert_nil @employee.reload.manager_id
      end
    end

    test "non administrator cannot access employee administration" do
      sign_in_as(@employee)

      get admin_users_path

      assert_response :forbidden
    end

    test "administrator creates employee with manager" do
      sign_in_as(@administrator)

      assert_difference("User.count", 1) do
        post admin_users_path, params: { user: {
          name: "New Employee", email_address: " New@Example.Test ",
          password: "new-password", password_confirmation: "new-password",
          role: "employee", manager_id: @manager.id, active: true
        } }
      end

      assert_redirected_to admin_users_path
      user = User.order(:id).last
      assert_equal "new@example.test", user.email_address
      assert_equal @manager, user.manager
    end

    test "administrator updates employee without changing password" do
      sign_in_as(@administrator)

      patch admin_user_path(@employee), params: { user: {
        name: "Updated Employee", email_address: @employee.email_address,
        password: "", password_confirmation: "", role: "employee",
        manager_id: @manager.id, active: true
      } }

      assert_redirected_to admin_users_path
      assert @employee.reload.authenticate("test-password")
      assert_equal @manager, @employee.manager
    end

    test "administrator cannot assign inactive manager" do
      @manager.update!(active: false)
      sign_in_as(@administrator)

      patch admin_user_path(@employee), params: { user: {
        name: @employee.name, email_address: @employee.email_address,
        role: "employee", manager_id: @manager.id, active: true
      } }

      assert_response :unprocessable_entity
      assert_nil @employee.reload.manager
    end

    test "shows validation errors in Russian" do
      sign_in_as(@administrator)

      post admin_users_path, params: { user: {
        name: "Duplicate email", email_address: @employee.email_address,
        password: "new-password", password_confirmation: "new-password",
        role: "employee", active: true
      } }

      assert_response :unprocessable_entity
      assert_select ".error-summary li", text: "Электронная почта: уже используется"
      assert_select ".error-summary", text: /has already been taken/, count: 0
    end

    test "shows invalid employee fields and password confirmation in Russian" do
      sign_in_as(@administrator)

      post admin_users_path, params: { user: {
        name: "Example User", email_address: "new@example.test", birthday_on: "invalid",
        password: "new-password", password_confirmation: "different", role: "unknown", active: true
      } }

      assert_response :unprocessable_entity
      assert_select ".error-summary li", text: "День рождения: содержит неверную дату"
      assert_select ".error-summary li", text: "Роль: недопустимое значение"
      assert_select ".error-summary li", text: "Подтверждение пароля: не совпадает с паролем"
    end

    test "administrator cannot create or replace a password with a short value" do
      sign_in_as(@administrator)

      assert_no_difference("User.count") do
        post admin_users_path, params: { user: {
          name: "New Employee", email_address: "new@example.test", password: "1",
          password_confirmation: "1", role: "employee", active: true
        } }
      end
      assert_response :unprocessable_entity
      assert_select ".error-summary li", text: "Пароль: длина меньше 12 символов"

      patch admin_user_path(@employee), params: { user: { password: "short" } }
      assert_response :unprocessable_entity
      assert @employee.reload.authenticate("test-password")
    end

    test "last active administrator cannot deactivate or demote their account" do
      sign_in_as(@administrator)
      session_record = @administrator.sessions.last

      [ { active: false }, { role: "employee" } ].each do |attributes|
        patch admin_user_path(@administrator), params: { user: attributes }
        assert_response :unprocessable_entity
        assert_select ".error-summary li", text: "Нельзя удалить последнего активного администратора"
        assert @administrator.reload.active?
        assert @administrator.administrator?
        assert Session.exists?(session_record.id)
      end

      get admin_users_path
      assert_response :success
    end

    test "administrator may hand over access before deactivating their account" do
      replacement = create_user("replacement@example.test", role: :administrator)
      sign_in_as(@administrator)

      patch admin_user_path(@administrator), params: { user: { active: false } }

      assert_redirected_to admin_users_path
      assert_not @administrator.reload.active?
      assert replacement.reload.active?
      assert replacement.administrator?
      assert_empty @administrator.sessions.reload
    end

    test "invalid non-finite birthday shows form errors and can be corrected" do
      sign_in_as(@administrator)

      [ "infinity", "-infinity" ].each do |invalid_date|
        patch admin_user_path(@employee), params: { user: { birthday_on: invalid_date } }
        assert_response :unprocessable_entity
        assert_select ".error-summary li", text: "День рождения: содержит неверную дату"
        assert_select "input[name='user[birthday_on]']", count: 1
        assert_nil @employee.reload.birthday_on
      end

      patch admin_user_path(@employee), params: { user: { birthday_on: "1980-05-04" } }
      assert_redirected_to admin_users_path
      assert_equal Date.new(1980, 5, 4), @employee.reload.birthday_on
    end

    test "edit form renders a persisted employee with a legacy non-finite birthday" do
      employee = @employee
      employee.birthday_on = "infinity"
      html = ApplicationController.render(partial: "admin/users/form",
        locals: { user: employee }, assigns: { manager_options: [], region_options: [] })

      assert_includes html, 'name="user[birthday_on]"'
    end

    test "administrator receives a field error for NUL-containing passwords without account changes" do
      sign_in_as(@administrator)
      invalid_password = "invalid\0password"
      json_headers = { "CONTENT_TYPE" => "application/json", "ACCEPT" => "text/html" }

      assert_no_difference("User.count") do
        post admin_users_path, params: { user: {
          name: "New Employee", email_address: "new@example.test", password: invalid_password,
          password_confirmation: invalid_password, role: "employee", active: true
        } }.to_json, headers: json_headers
      end
      assert_response :unprocessable_entity
      assert_select ".error-summary li", text: "Пароль: содержит недопустимый символ"

      original_digest = @employee.password_digest
      patch admin_user_path(@employee), params: { user: {
        name: "Changed Employee", password: invalid_password, password_confirmation: invalid_password
      } }.to_json, headers: json_headers
      assert_response :unprocessable_entity
      assert_select ".error-summary li", text: "Пароль: содержит недопустимый символ"
      assert_equal original_digest, @employee.reload.password_digest
      assert_not_equal "Changed Employee", @employee.name
      assert @employee.authenticate("test-password")
    end

    test "administrator selects employee city and time zone follows it" do
      sign_in_as(@administrator)

      patch admin_user_path(@employee), params: { user: { city: "Братск" } }
      assert_response :redirect
      assert_equal "Братск", @employee.reload.city
      assert_equal "Asia/Irkutsk", @employee.time_zone

      patch admin_user_path(@employee), params: { user: { city: "Минск" } }
      assert_response :redirect
      assert_equal "Europe/Minsk", @employee.reload.time_zone

      patch admin_user_path(@employee), params: { user: { city: "Неизвестный город" } }
      assert_response :unprocessable_entity
      assert_equal "Минск", @employee.reload.city
    end

    private

    def create_user(email_address, role: :employee)
      User.create!(name: "Example User", email_address:, password: "test-password", role:)
    end
  end
end
