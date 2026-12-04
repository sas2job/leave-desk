# Chrome 158 rejects the wildcard origin that Capybara 3.40.0 uses when it
# clears site data between system tests. Keep the cookie clearing behavior and
# clear local storage for the application origin instead of "*".
module CapybaraChromeResetHelper
  private

  def execute_cdp(cmd, params = {})
    return super unless cmd == "Storage.clearDataForOrigin" && params[:origin] == "*"

    super("Network.clearBrowserCookies")
    return unless params[:storageTypes].to_s.include?("local_storage")

    origin = Capybara.current_session.server&.base_url
    origin ||= Capybara.app_host
    return unless origin

    super(cmd, origin: origin, storageTypes: "local_storage")
  end
end

ActiveSupport.on_load(:action_dispatch_system_test_case) do
  Capybara::Selenium::Driver::ChromeDriver.prepend(CapybaraChromeResetHelper)
end
