# frozen_string_literal: true

require "test_helper"
require "tmpdir"

class Flightdeck::CodeownersTest < ActiveSupport::TestCase
  test "the last matching rule wins" do
    owners = codeowners(<<~TEXT)
      *                 @acme/everyone
      /app/jobs/        @acme/jobs
      /app/jobs/billing @acme/billing
    TEXT

    assert_equal %w[billing], owners.owners_for_path("app/jobs/billing/charge_job.rb")
    assert_equal %w[jobs], owners.owners_for_path("app/jobs/sync_job.rb")
    assert_equal %w[everyone], owners.owners_for_path("lib/thing.rb")
  end

  test "a later rule with no owners leaves the path unowned" do
    owners = codeowners(<<~TEXT)
      /app/ @acme/app
      /app/jobs/legacy/
    TEXT

    assert_empty owners.owners_for_path("app/jobs/legacy/old_job.rb")
  end

  test "a pattern without a leading or inner slash matches at any depth" do
    owners = codeowners("jobs/ @a\n*.rake @b\n")

    assert_equal %w[a], owners.owners_for_path("components/sales/app/jobs/report_job.rb")
    assert_equal %w[b], owners.owners_for_path("lib/tasks/seed.rake")
  end

  test "a pattern with an inner slash is anchored to the root" do
    owners = codeowners("app/jobs @a\n")

    assert_equal %w[a], owners.owners_for_path("app/jobs/thing_job.rb")
    assert_empty owners.owners_for_path("components/sales/app/jobs/thing_job.rb")
  end

  test "a trailing slash matches directory descendants only, not a file of the same name" do
    owners = codeowners("/app/jobs/ @a\n")

    assert_equal %w[a], owners.owners_for_path("app/jobs/thing_job.rb")
    assert_empty owners.owners_for_path("app/jobs")
  end

  test "dir/* and /* cover direct children only" do
    owners = codeowners("/* @root\n/app/jobs/* @a\n")

    assert_equal %w[root], owners.owners_for_path("Gemfile")
    assert_empty owners.owners_for_path("lib/thing.rb")
    assert_equal %w[a], owners.owners_for_path("app/jobs/thing_job.rb")
    assert_empty owners.owners_for_path("app/jobs/billing/thing_job.rb")
  end

  test "double stars cross directories and single stars do not" do
    owners = codeowners("**/billing/*_job.rb @a\ncomponents/**/report.rb @b\n/app/j?bs/one_*.rb @c\n")

    assert_equal %w[a], owners.owners_for_path("billing/charge_job.rb")
    assert_equal %w[a], owners.owners_for_path("components/sales/billing/charge_job.rb")
    assert_empty owners.owners_for_path("billing/nested/charge_job.rb")
    assert_equal %w[b], owners.owners_for_path("components/a/b/report.rb")
    assert_equal %w[c], owners.owners_for_path("app/jobs/one_x.rb")
  end

  test "patterns are matched literally apart from their wildcards" do
    owners = codeowners("/app/a+b.c/ @a\n")

    assert_equal %w[a], owners.owners_for_path("app/a+b.c/job.rb")
    assert_empty owners.owners_for_path("app/aab-c/job.rb")
  end

  test "comments, inline comments, blank lines, BOM, and escaped spaces are understood" do
    owners = codeowners("\uFEFF# a comment\r\n\r\n/my\\ dir/ @a # who to ask\r\n")

    assert_equal %w[a], owners.owners_for_path("my dir/job.rb")
  end

  test "an escaped hash, bare slash, and negation are ignored" do
    owners = codeowners("* @default\n\\#hash/ @b\n/ @c\n!/app/jobs/ @d\n")

    assert_equal %w[default], owners.owners_for_path("#hash/job.rb")
    assert_equal %w[default], owners.owners_for_path("app/jobs/thing_job.rb")
  end

  test "GitLab section headers are skipped rather than treated as path rules" do
    owners = codeowners(<<~TEXT)
      [Backend] @acme/default
      /app/jobs/billing/ @acme/billing
      ^[Security][2] @acme/security
      /app/jobs/security/ @acme/security
    TEXT

    assert_equal %w[billing], owners.owners_for_path("app/jobs/billing/charge_job.rb")
    assert_equal %w[security], owners.owners_for_path("app/jobs/security/rotate_keys_job.rb")
    assert_empty owners.owners_for_path("[Backend]")
  end

  test "double stars inside a segment do not cross directories" do
    owners = codeowners("* @default\n/app/jobs/bill**_job.rb @b\n")

    assert_equal %w[b], owners.owners_for_path("app/jobs/billing_job.rb")
    assert_equal %w[default], owners.owners_for_path("app/jobs/billing/nested_job.rb")
  end

  test "a trailing double star covers everything below" do
    owners = codeowners("* @default\n/components/** @b\n")

    assert_equal %w[b], owners.owners_for_path("components/sales/app/job.rb")
    assert_equal %w[default], owners.owners_for_path("components")
    assert_equal %w[default], owners.owners_for_path("lib/job.rb")

    root_all = codeowners("/** @all\n")
    assert_equal %w[all], root_all.owners_for_path("README.md")
    assert_equal %w[all], root_all.owners_for_path("app/jobs/a.rb")

    wildcard_nested = codeowners("/app/jobs/*/** @nested\n")
    assert_equal %w[nested], wildcard_nested.owners_for_path("app/jobs/billing/job.rb")
    assert_empty wildcard_nested.owners_for_path("app/jobs/job.rb")

    root_nested = codeowners("/*/** @sub\n")
    assert_equal %w[sub], root_nested.owners_for_path("app/job.rb")
    assert_empty root_nested.owners_for_path("job.rb")
  end

  test "escaped wildcards are literal" do
    owners = codeowners("* @default\n/app/jobs/\\*.rb @b\n/app/w\\?t.rb @c\n")

    assert_equal %w[default], owners.owners_for_path("app/jobs/charge.rb")
    assert_equal %w[b], owners.owners_for_path("app/jobs/*.rb")
    assert_equal %w[default], owners.owners_for_path("app/wat.rb")
    assert_equal %w[c], owners.owners_for_path("app/w?t.rb")
  end

  test "a stray trailing backslash is literal rather than an error" do
    assert_empty codeowners("* @default\napp\\\n").owners_for_path("app\\")
  end

  test "owners read without their org when unambiguous, and emails stay whole" do
    assert_equal %w[billing alice ops@acme.test],
                 codeowners("* @acme/billing @alice ops@acme.test\n").owners_for_path("a.rb")
  end

  test "colliding short owner names preserve distinguishing prefixes" do
    owners = codeowners(<<~TEXT)
      /app/jobs/a/ @org-a/platform @org-a/billing
      /app/jobs/b/ @org-b/platform
      /app/jobs/c/ @acme/alice @alice
      /app/jobs/d/ @acme/Unowned
      /app/jobs/e/ @Unowned
    TEXT

    assert_equal %w[org-a/platform billing], owners.owners_for_path("app/jobs/a/job.rb")
    assert_equal %w[org-b/platform], owners.owners_for_path("app/jobs/b/job.rb")
    assert_equal %w[acme/alice alice], owners.owners_for_path("app/jobs/c/job.rb")
    assert_equal %w[acme/Unowned], owners.owners_for_path("app/jobs/d/job.rb")
    assert_equal %w[@Unowned], owners.owners_for_path("app/jobs/e/job.rb")
  end

  test "a job class resolves through the file that defines it" do
    with_codeowners do |owners|
      assert_equal %w[billing], owners.owners_for_class("Billing::ChargeSubscriptionJob")
      assert_equal %w[growth mobile], owners.owners_for_class("Notifications::PushJob")
    end
  end

  test "the sample CODEOWNERS gives overlapping and overriding owners" do
    with_codeowners do |owners|
      assert_equal %w[billing finance], owners.owners_for_class("Billing::SyncInvoicesJob")
      assert_equal %w[security alice], owners.owners_for_class("Security::RotateKeysJob")
      assert_equal %w[platform], owners.owners_for_class("Legacy::ExportCsvJob")
      assert_empty owners.owners_for_class("Legacy::ImportCsvJob")
    end
  end

  test "class resolution maps via autoload paths without loading or executing the job file" do
    Dir.mktmpdir do |dir|
      root = File.realpath(dir)
      FileUtils.mkdir_p(File.join(root, ".github"))
      FileUtils.mkdir_p(File.join(root, "app/jobs/danger"))
      File.write(File.join(root, ".github/CODEOWNERS"), "/app/jobs/danger/ @acme/sec\n")
      File.write(File.join(root, "app/jobs/danger/do_not_load_job.rb"), "raise 'must not be loaded!'\n")

      owners = Flightdeck::Codeowners.new(
        File.read(File.join(root, ".github/CODEOWNERS")),
        path: File.join(root, ".github/CODEOWNERS")
      )
      owners.define_singleton_method(:autoload_roots) { [ [ File.join(root, "app/jobs"), nil ] ] }

      assert_equal %w[sec], owners.owners_for_class("Danger::DoNotLoadJob")
      refute Object.const_defined?(:Danger, false)
    end
  end

  test "autoload-path resolution ignores symlinks pointing outside the repository" do
    Dir.mktmpdir do |outside|
      Dir.mktmpdir do |dir|
        root = File.realpath(dir)
        outside_real = File.realpath(outside)
        FileUtils.mkdir_p(File.join(root, ".github"))
        FileUtils.mkdir_p(File.join(root, "app/jobs"))
        File.write(File.join(root, ".github/CODEOWNERS"), "/app/jobs/external/ @acme/ext\n")
        File.write(File.join(outside_real, "sync_job.rb"), "module External; class SyncJob; end; end\n")
        File.symlink(outside_real, File.join(root, "app/jobs/external"))

        owners = Flightdeck::Codeowners.new(
          File.read(File.join(root, ".github/CODEOWNERS")),
          path: File.join(root, ".github/CODEOWNERS")
        )
        owners.define_singleton_method(:autoload_roots) { [ [ File.join(root, "app/jobs"), nil ] ] }

        assert_empty owners.owners_for_class("External::SyncJob")
      end
    end
  end

  test "class resolution falls back to already-loaded constants defined in non-standard paths" do
    Dir.mktmpdir do |dir|
      root = File.realpath(dir)
      FileUtils.mkdir_p(File.join(root, ".github"))
      FileUtils.mkdir_p(File.join(root, "lib/custom"))
      File.write(File.join(root, ".github/CODEOWNERS"), "/lib/custom/ @acme/custom\n")
      source_file = File.join(root, "lib/custom/nested_jobs.rb")
      File.write(source_file, "module FlightdeckCustomOuter; class InnerJob; end; end\n")
      load source_file

      owners = Flightdeck::Codeowners.new(
        File.read(File.join(root, ".github/CODEOWNERS")),
        path: File.join(root, ".github/CODEOWNERS")
      )

      assert_equal %w[custom], owners.owners_for_class("FlightdeckCustomOuter::InnerJob")
    ensure
      Object.send(:remove_const, :FlightdeckCustomOuter) if Object.const_defined?(:FlightdeckCustomOuter, false)
    end
  end

  test "unresolved classes are not negatively cached before they are loaded" do
    Dir.mktmpdir do |dir|
      root = File.realpath(dir)
      FileUtils.mkdir_p(File.join(root, ".github"))
      FileUtils.mkdir_p(File.join(root, "lib/custom"))
      File.write(File.join(root, ".github/CODEOWNERS"), "/lib/custom/ @acme/late\n")
      source_file = File.join(root, "lib/custom/late_jobs.rb")
      File.write(source_file, "module FlightdeckLateOuter; class LateJob; end; end\n")

      owners = Flightdeck::Codeowners.new(
        File.read(File.join(root, ".github/CODEOWNERS")),
        path: File.join(root, ".github/CODEOWNERS")
      )

      assert_empty owners.owners_for_class("FlightdeckLateOuter::LateJob")

      load source_file
      assert_equal %w[late], owners.owners_for_class("FlightdeckLateOuter::LateJob")
    ensure
      Object.send(:remove_const, :FlightdeckLateOuter) if Object.const_defined?(:FlightdeckLateOuter, false)
    end
  end

  test "class resolution does not trigger pending autoloads" do
    with_codeowners do |owners|
      mod = Module.new
      mod.autoload(:PendingBoomJob, File.expand_path("nonexistent_pending_file", __dir__))
      Object.const_set(:FlightdeckAutoloadGuard, mod)

      assert_empty owners.owners_for_class("FlightdeckAutoloadGuard::PendingBoomJob")
    ensure
      Object.send(:remove_const, :FlightdeckAutoloadGuard) if Object.const_defined?(:FlightdeckAutoloadGuard, false)
    end
  end

  test "a class that is gone, invalid, non-string, or outside the repo has no owners" do
    with_codeowners do |owners|
      assert_empty owners.owners_for_class("Gone::SinceDeployedJob")
      assert_empty owners.owners_for_class("not a constant")
      assert_empty owners.owners_for_class("../secret")
      assert_empty owners.owners_for_class("Billing::../../etc/passwd")
      assert_empty owners.owners_for_class(nil)
      assert_empty owners.owners_for_class([ "Billing::ChargeSubscriptionJob" ])
      assert_empty owners.owners_for_class("ActionMailer::MailDeliveryJob")
      assert_empty owners.owners_for_class("String")
    end
  end

  test "class owners cache stays bounded on arbitrary class names" do
    with_codeowners do |owners|
      owners.define_singleton_method(:relative_source_file) { |name| "app/jobs/billing/#{name}.rb" }
      limit = Flightdeck::Codeowners::MAX_CLASS_CACHE_ENTRIES
      (limit + 25).times { |i| owners.owners_for_class("Synthetic::Job#{i}") }

      assert_equal limit, owners.instance_variable_get(:@class_owners).size
    end
  end

  test "patterns are relative to the repo root when the file sits in .github, .gitlab, or docs" do
    Dir.mktmpdir do |dir|
      dir = File.realpath(dir)
      [ ".github", ".gitlab", "docs" ].each do |nested|
        owners = Flightdeck::Codeowners.new("", path: File.join(dir, nested, "CODEOWNERS"))
        assert_equal dir, owners.send(:root)
      end

      assert_equal dir, Flightdeck::Codeowners.new("", path: File.join(dir, "CODEOWNERS")).send(:root)
    end
  end

  test "a symlinked CODEOWNERS file keeps root anchored at the repository" do
    Dir.mktmpdir do |shared|
      Dir.mktmpdir do |repo|
        repo_real = File.realpath(repo)
        target = File.join(shared, "CODEOWNERS")
        File.write(target, "/app/jobs/ @acme/shared\n")
        FileUtils.mkdir_p(File.join(repo_real, ".github"))
        link = File.join(repo_real, ".github/CODEOWNERS")
        File.symlink(target, link)

        with_codeowners(link) do |owners|
          assert_not_nil owners
          assert_equal repo_real, owners.send(:root)
          assert_equal %w[shared], owners.owners_for_path("app/jobs/a.rb")
        end
      end
    end
  end

  test "current is nil when unconfigured, missing, a directory, or unreadable" do
    assert_nil Flightdeck::Codeowners.current

    with_codeowners(".github/NOPE") { assert_nil Flightdeck::Codeowners.current }
    with_codeowners(".github") { assert_nil Flightdeck::Codeowners.current }

    Dir.mktmpdir do |dir|
      unreadable = File.join(dir, "CODEOWNERS")
      File.write(unreadable, "* @a\n")
      File.chmod(0o000, unreadable)

      with_codeowners(unreadable) do
        # Root (UID 0 in some CI containers) bypasses 0000 permissions.
        assert_nil Flightdeck::Codeowners.current unless Process.euid.zero?
      end
    ensure
      File.chmod(0o644, unreadable) if unreadable && File.exist?(unreadable)
    end
  end

  test "current re-parses only when the file changes and is thread-safe" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "CODEOWNERS")
      File.write(path, "* @a\n")

      with_codeowners(path) do
        first = Flightdeck::Codeowners.current
        results = Array.new(4) { Thread.new { Flightdeck::Codeowners.current } }.map(&:value)
        results.each { |instance| assert_same first, instance }

        File.write(path, "* @b\n")
        File.utime(Time.now, Time.now + 10, path)
        assert_equal %w[b], Flightdeck::Codeowners.current.owners_for_path("a.rb")
      end
    end
  end

  private
    def codeowners(source) = Flightdeck::Codeowners.new(source)

    def with_codeowners(path = ".github/CODEOWNERS")
      Flightdeck.config.codeowners_path = path
      Flightdeck::Codeowners.reset!
      yield Flightdeck::Codeowners.current
    ensure
      Flightdeck.config.codeowners_path = nil
      Flightdeck::Codeowners.reset!
    end
end
