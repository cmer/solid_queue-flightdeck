# frozen_string_literal: true

Flightdeck.configure do |config|
  config.base_controller_class = ENV["FLIGHTDECK_TEST_BASE_CONTROLLER"] if ENV["FLIGHTDECK_TEST_BASE_CONTROLLER"].present?
  config.codeowners_path = ENV["FLIGHTDECK_TEST_CODEOWNERS_PATH"] if ENV["FLIGHTDECK_TEST_CODEOWNERS_PATH"].present?
end
