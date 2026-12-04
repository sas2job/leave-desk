# Be sure to restart your server when you modify this file.

# Configure parameters to be partially matched (e.g. passw matches password) and filtered from the log file.
# Use this to limit dissemination of sensitive information.
# See the ActiveSupport::ParameterFilter documentation for supported notations and behaviors.
Rails.application.config.filter_parameters += [
  :passw, :email, :secret, :token, :_key, :crypt, :salt, :certificate, :otp, :ssn, :cvv, :cvc,
  :name, :city, :birthday_on, :employee_comment, :review_comment, :recall,
  :legal_review, :child_born_on, :care_relationship, :resumes_request_id,
  :annual_policy, :annual_leave_year, :annual_leave_adjustment, :annual_leave_basis,
  :extended_annual_leave, :annual_base_days, :annual_additional_days
]
