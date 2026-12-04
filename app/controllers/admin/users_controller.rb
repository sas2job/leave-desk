module Admin
  class UsersController < ApplicationController
    wrap_parameters false
    rescue_from ActiveRecord::RecordNotUnique, with: :render_duplicate_email

    before_action :require_administrator
    before_action :set_user, only: :edit
    before_action :set_manager_options, only: %i[new edit]

    def index
      @users = User.includes(:manager, :region).order(:name, :id)
    end

    def new
      @user = User.new(active: true)
    end

    def create
      attributes = user_params
      @user = User.new(attributes)

      if @user.save
        redirect_to admin_users_path, notice: "Сотрудник создан."
      else
        set_manager_options
        render :new, status: :unprocessable_entity
      end
    end

    def edit
    end

    def update
      attributes = user_params
      attributes = attributes.except(:password, :password_confirmation) if attributes[:password].blank?
      set_user

      if @user.update(attributes)
        redirect_to admin_users_path, notice: "Сотрудник обновлён."
      else
        set_manager_options
        render :edit, status: :unprocessable_entity
      end
    end

    private

    def render_duplicate_email(error)
      cause = error.cause
      unless cause.is_a?(PG::UniqueViolation) &&
          cause.result.error_field(PG::Result::PG_DIAG_CONSTRAINT_NAME) == "index_users_on_lower_email_address"
        raise error
      end

      @user.errors.add(:email_address, :taken)
      set_manager_options
      render action_name == "create" ? :new : :edit, status: :unprocessable_entity
    end

    def require_administrator
      head :forbidden unless Current.user.administrator?
    end

    def set_user
      @user = User.find(params[:id])
    end

    def set_manager_options
      @manager_options = User.manager.where(active: true).where.not(id: @user&.id).order(:name)
      @region_options = Region.order(:name)
    end

    def user_params
      fields = %i[name email_address city region_id birthday_on password password_confirmation role manager_id active
        extended_annual_leave annual_base_days annual_additional_days annual_leave_basis]
      raw = params[:user]
      raise ActionController::ParameterMissing, :user unless raw.is_a?(ActionController::Parameters)

      require_known_fields!(raw, *fields, container: "user",
        example: '{"user":{"name":"Сотрудник","email_address":"user@example.test",' \
          '"city":"Казань","region_id":"1","password":"example-password",' \
          '"password_confirmation":"example-password","role":"employee","active":true}}')
      require_string_fields!(raw, :name, :email_address, :city, :birthday_on, :password, :password_confirmation,
        :role, :annual_leave_basis)
      require_identifier_fields!(raw, :manager_id, :region_id)
      if raw[:active].is_a?(Array) || raw[:active].is_a?(ActionController::Parameters)
        raise ActionController::BadRequest, "Expected scalar active value"
      end
      %i[annual_base_days annual_additional_days].each do |field|
        next unless raw.key?(field)

        value = raw[field]
        unless value.is_a?(Integer) || value.is_a?(String) && value.match?(/\A\d+\z/)
          raise ActionController::BadRequest, "Expected a whole number for #{field}"
        end
      end
      if raw.key?(:extended_annual_leave) && ![ true, false, 0, 1, "0", "1" ].include?(raw[:extended_annual_leave])
        raise ActionController::BadRequest, "Invalid annual entitlement flag"
      end
      params.expect(user: fields)
    end
  end
end
