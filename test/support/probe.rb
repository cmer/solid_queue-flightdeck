# frozen_string_literal: true

# Runs in a fresh process (see test/boot_test.rb) so that it can boot the dummy
# app under configuration that cannot be changed once Zeitwerk has loaded the
# engine's controllers. Prints a single JSON line on stdout.

require "json"

result = { "booted" => false }

begin
  require_relative "../dummy/config/environment"
  result["booted"] = true
  result["adapter_touched"] = ActiveRecord::Base.connection_pool.connected?
  result["codeowners_read"] = !!(defined?(Flightdeck::Codeowners) && Flightdeck::Codeowners.instance_variable_get(:@current))
  result["base_controller"] = Flightdeck::ApplicationController.superclass.name

  if ENV["FLIGHTDECK_PROBE_UNMIGRATED_BATCHES"].present?
    require "rack/test"

    ActiveRecord::Schema.verbose = false
    load Rails.root.join("db", "schema.rb")
    connection = SolidQueue::Record.connection
    connection.drop_table(:solid_queue_batch_executions, if_exists: true)
    connection.drop_table(:solid_queue_batches, if_exists: true)
    connection.remove_column(:solid_queue_jobs, :batch_id) if connection.column_exists?(:solid_queue_jobs, :batch_id)
    connection.schema_cache.clear!
    SolidQueue::Job.reset_column_information

    job = SolidQueue::Job.create!(
      queue_name: "default",
      class_name: "ImportRowJob",
      arguments: { "job_class" => "ImportRowJob", "arguments" => [] }
    )

    result["batches_available"] = Flightdeck::BatchesQuery.available?

    session = Rack::Test::Session.new(Rails.application)
    auth = { "HTTP_AUTHORIZATION" => ActionController::HttpAuthentication::Basic.encode_credentials("pilot", "secret") }

    session.get "/flightdeck/jobs", {}, auth
    result["jobs_status"] = session.last_response.status
    result["jobs_has_batches_link"] = session.last_response.body.include?("/flightdeck/batches")

    session.get "/flightdeck/jobs/#{job.id}", {}, auth
    result["job_show_status"] = session.last_response.status
    result["job_show_has_part_of"] = session.last_response.body.include?("fd-part-of")

    session.get "/flightdeck/batches", {}, auth
    result["batches_status"] = session.last_response.status
    result["batches_location"] = session.last_response.headers["Location"]
  elsif ENV["FLIGHTDECK_PROBE_REQUEST"].present?
    require "rack/test"

    mount = ENV["FLIGHTDECK_PROBE_MOUNT"].presence || "/flightdeck"
    session = Rack::Test::Session.new(Rails.application)

    session.get mount
    result["without_host_token"] = session.last_response.status

    session.get mount, {}, { "HTTP_X_HOST_TOKEN" => "hosted" }
    result["with_host_token"] = session.last_response.status
    body = session.last_response.body
    result["with_host_token_body_has_shell"] = body.include?("fd-app")
    result["with_host_token_error"] = body[/<title>(.*?)<\/title>/m, 1] unless session.last_response.ok?
    result["turbo_root"] = body[/<meta name="turbo-root" content="([^"]*)"/, 1]
    result["nav_hrefs"] = body.scan(/<a class="fd-nav-link[^"]*" href="([^"]*)"/).flatten
  end
rescue Exception => error # rubocop:disable Lint/RescueException
  result["error"] = "#{error.class}: #{error.message}"
  result["backtrace"] = error.backtrace&.first(5)
end

puts JSON.generate(result)
