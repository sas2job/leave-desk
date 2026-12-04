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

# Turbo can replace the document while Capybara is checking visibility of a
# node found in the previous document. Chrome 158 reports that stale node as an
# UnknownError instead of StaleElementReferenceError, so let the selector query
# retry instead of failing the test.
module CapybaraChromeStaleNodeHelper
  STALE_NODE_MESSAGE = "Node with given id does not belong to the document"

  def visible?
    super
  rescue Selenium::WebDriver::Error::UnknownError => e
    raise unless e.message.include?(STALE_NODE_MESSAGE)

    false
  end
end

ActiveSupport.on_load(:action_dispatch_system_test_case) do
  Capybara::Selenium::Driver::ChromeDriver.prepend(CapybaraChromeResetHelper)
  Capybara::Selenium::ChromeNode.prepend(CapybaraChromeStaleNodeHelper)
end
