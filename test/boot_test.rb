# frozen_string_literal: true

require "test_helper"
require "open3"
require "tmpdir"

class Flightdeck::BootTest < ActiveSupport::TestCase
  PROBE = File.expand_path("support/probe.rb", __dir__)

  test "the engine boots without ever touching the database" do
    result = probe(
      "DATABASE_URL" => "sqlite3:/flightdeck-does-not-exist/nowhere.sqlite3"
    )

    assert result["booted"], "dummy app failed to boot: #{result["error"]} #{result["backtrace"]}"
    refute result["adapter_touched"], "an initializer opened a database connection at boot"
  end

  test "configuring codeowners_path (missing or existing) never touches the database or reads the file at boot" do
    [ ".github/MISSING_CODEOWNERS", ".github/CODEOWNERS" ].each do |path|
      result = probe(
        "DATABASE_URL" => "sqlite3:/flightdeck-does-not-exist/nowhere.sqlite3",
        "FLIGHTDECK_TEST_CODEOWNERS_PATH" => path
      )

      assert result["booted"], "dummy app failed to boot for #{path}: #{result["error"]} #{result["backtrace"]}"
      refute result["adapter_touched"], "configuring codeowners_path=#{path} opened a database connection at boot"
      refute result["codeowners_read"], "codeowners_path=#{path} must not be read at boot"
    end
  end

  test "a configured base_controller_class becomes the superclass and its filters run" do
    result = probe(
      "FLIGHTDECK_TEST_BASE_CONTROLLER" => "HostBaseController",
      "FLIGHTDECK_PROBE_REQUEST" => "1"
    )

    assert result["booted"], "dummy app failed to boot: #{result["error"]} #{result["backtrace"]}"
    assert_equal "HostBaseController", result["base_controller"]

    assert_equal 403, result["without_host_token"],
                 "the host's own before_action must be able to reject the request"
    assert_equal 200, result["with_host_token"],
                 "Flightdeck must not add its own 401 on top of host authentication"
    assert result["with_host_token_body_has_shell"], "the dashboard shell did not render"
  end

  # Regression: the layout used to call route helpers through the host's
  # mounted-route proxy, hardcoded as `flightdeck`. That method's name comes
  # from the mount's route name, so `namespace :admin { mount ... }` (route
  # name admin_flightdeck) left every page raising NameError. This boots a host
  # whose only mount is namespaced — the `flightdeck` proxy does not exist in
  # the process — and whose own `jobs_path` competes with the engine's.
  test "the dashboard renders when the only mount is inside a namespace" do
    result = probe(
      "FLIGHTDECK_TEST_NAMESPACED_MOUNT" => "1",
      "FLIGHTDECK_TEST_BASE_CONTROLLER" => "HostBaseController",
      "FLIGHTDECK_PROBE_REQUEST" => "1",
      "FLIGHTDECK_PROBE_MOUNT" => "/admin/jobs"
    )

    assert result["booted"], "dummy app failed to boot: #{result["error"]} #{result["backtrace"]}"
    assert_equal 200, result["with_host_token"],
                 "the dashboard did not render under the namespaced mount: #{result["with_host_token_error"]}"
    assert_equal "/admin/jobs/", result["turbo_root"]

    hrefs = result["nav_hrefs"]
    assert_operator hrefs.size, :>=, 5, "expected the sidebar links, got #{hrefs.inspect}"
    hrefs.each do |href|
      assert href.start_with?("/admin/jobs/"),
             "nav link #{href.inspect} is not under the namespaced mount (the host's own jobs_path must not win)"
    end
  end

  test "without a base controller the engine still refuses unauthenticated requests" do
    result = probe("FLIGHTDECK_PROBE_REQUEST" => "1")

    assert result["booted"], "dummy app failed to boot: #{result["error"]} #{result["backtrace"]}"
    assert_equal "ActionController::Base", result["base_controller"]
    assert_equal 401, result["without_host_token"]
    assert_equal 401, result["with_host_token"]
  end

  test "without the batches migration, batches stay hidden and ordinary pages still render" do
    Dir.mktmpdir do |dir|
      db_path = File.join(dir, "unmigrated.sqlite3")
      result = probe(
        "DATABASE_URL" => "sqlite3:#{db_path}",
        "FLIGHTDECK_USERNAME" => "pilot",
        "FLIGHTDECK_PASSWORD" => "secret",
        "FLIGHTDECK_PROBE_UNMIGRATED_BATCHES" => "1"
      )

      assert result["booted"], "dummy app failed to boot: #{result["error"]} #{result["backtrace"]}"
      assert_nil result["error"], "unmigrated probe failed: #{result["error"]} #{result["backtrace"]}"
      refute result["batches_available"]
      assert_equal 200, result["jobs_status"]
      refute result["jobs_has_batches_link"]
      assert_equal 200, result["job_show_status"]
      refute result["job_show_has_part_of"]
      assert_equal 302, result["batches_status"]
      assert_match(%r{/flightdeck/\z}, result["batches_location"])
    end
  end

  private
    def probe(env = {})
      base = {
        "RAILS_ENV" => "test",
        "FLIGHTDECK_USERNAME" => nil,
        "FLIGHTDECK_PASSWORD" => nil,
        "FLIGHTDECK_TEST_BASE_CONTROLLER" => nil,
        "FLIGHTDECK_TEST_CODEOWNERS_PATH" => nil,
        "FLIGHTDECK_TEST_NAMESPACED_MOUNT" => nil,
        "FLIGHTDECK_PROBE_REQUEST" => nil,
        "FLIGHTDECK_PROBE_MOUNT" => nil,
        "FLIGHTDECK_PROBE_UNMIGRATED_BATCHES" => nil
      }

      stdout, stderr, status = Open3.capture3(base.merge(env), RbConfig.ruby, PROBE)
      assert_predicate status, :success?, "probe exited #{status.exitstatus}:\n#{stderr}"

      JSON.parse(stdout.lines.last.to_s)
    end
end
