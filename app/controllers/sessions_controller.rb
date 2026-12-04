class SessionsController < ApplicationController
  allow_unauthenticated_access only: %i[new create]
  def new
  end

  def create
    @email_address = params[:email_address] if params[:email_address].is_a?(String)
    limiter = LoginRateLimiter.new(ip_address: request.remote_ip, email_address: @email_address)
    case limiter.attempt { authenticate_and_start_session }
    when :blocked
      redirect_to new_session_path, alert: "Повторите попытку позже."
    when :authenticated
      redirect_to after_authentication_url
    when :failed
      flash.now[:alert] = "Неверный адрес электронной почты или пароль."
      render :new, status: :unprocessable_entity
    end
  end

  def destroy
    terminate_session
    redirect_to new_session_path, status: :see_other
  end

  private

  def authenticate_and_start_session
    password = params[:password]
    return false unless @email_address.present? && !@email_address.include?("\0") &&
      password.is_a?(String) && !password.include?("\0")

    user = User.authenticate_by(email_address: @email_address, password:)
    user&.active? && start_new_session_for(user)
  end
end
