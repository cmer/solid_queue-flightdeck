# frozen_string_literal: true

module Flightdeck
  # Answers "who owns this job class?" from the host's CODEOWNERS file.
  #
  # Rules follow GitHub's CODEOWNERS syntax: the last matching line wins, and a
  # matching line with no owners leaves the path unowned. GitLab `[Section]`
  # headers and `!` negations are skipped.
  #
  # Class names are resolved to repo-relative files via Rails's autoload paths
  # without constantizing or loading untrusted class names from the database.
  # Already-loaded constants (such as nested classes or collapsed directories)
  # fall back to `const_source_location` without triggering autoloads. A class
  # whose file cannot be found inside the repo has no owners.
  class Codeowners
    Rule = Struct.new(:regexp, :owners)

    # Directories CODEOWNERS may sit in; its patterns are relative to their parent.
    NESTED_IN = %w[.github .gitlab docs].freeze

    # Guard against unbounded cache growth from arbitrary class_name strings in the DB.
    MAX_CLASS_CACHE_ENTRIES = 2_000

    # Valid Ruby constant path (optionally root-qualified). Rejects path separators,
    # traversal segments, whitespace, and arbitrary expressions.
    CONSTANT_NAME = /\A(?:::)?[A-Z]\w*(?:::[A-Z]\w*)*\z/

    # GitLab CODEOWNERS section headers like `[Backend]` or `^[Security][2] @sec`.
    SECTION_HEADER = /\A\s*\^?\[[^\]]+\]/

    @cache_mutex = Mutex.new

    class << self
      # Read per request, not at boot, and re-parsed only when the file changes.
      def current
        configured = Flightdeck.config.codeowners_path.presence
        return nil unless configured

        resolved = resolve_path(configured)
        return nil unless resolved

        stat = File.stat(resolved)
        return nil unless stat.file?

        @cache_mutex.synchronize do
          return @current if @current&.matches_file?(resolved, stat)

          source = File.read(resolved, encoding: "UTF-8").scrub
          @current = new(source, path: resolved, mtime: stat.mtime, size: stat.size)
        end
      rescue SystemCallError
        nil
      end

      def reset!
        @cache_mutex.synchronize { @current = nil }
      end

      private
        # Resolve parent directory symlinks (e.g. /var -> /private/var on macOS)
        # without dereferencing a symlinked CODEOWNERS file itself, so `root`
        # stays the repository root even when CODEOWNERS is a symlink.
        def resolve_path(configured)
          expanded = File.expand_path(configured.to_s, Rails.root)
          dir = File.realpath(File.dirname(expanded))
          File.join(dir, File.basename(expanded))
        end
    end

    attr_reader :path, :mtime

    def initialize(source, path: nil, mtime: nil, size: nil)
      @path = path
      @mtime = mtime
      @size = size
      @rules = build_rules(source.to_s.delete_prefix("\uFEFF"))
      @class_owners = {}
      @class_owners_mutex = Mutex.new
    end

    def matches_file?(resolved_path, stat)
      path == resolved_path && mtime == stat.mtime && @size == stat.size
    end

    def owners_for_class(class_name)
      return [] unless class_name.is_a?(String)

      @class_owners_mutex.synchronize do
        return @class_owners[class_name] if @class_owners.key?(class_name)
      end

      file = relative_source_file(class_name)
      return [] unless file

      owners = owners_for_path(file)

      @class_owners_mutex.synchronize do
        return @class_owners[class_name] if @class_owners.key?(class_name)

        @class_owners.shift if @class_owners.size >= MAX_CLASS_CACHE_ENTRIES
        @class_owners[class_name] = owners
      end
    end

    def owners_for_path(relative_path)
      return [] unless relative_path.is_a?(String)

      @rules.reverse_each.find { |rule| rule.regexp.match?(relative_path) }&.owners || []
    end

    private
      def root
        return nil unless path

        @root ||= begin
          directory = File.dirname(path)
          base = NESTED_IN.include?(File.basename(directory)) ? File.dirname(directory) : directory
          File.realpath(base)
        rescue SystemCallError
          base
        end
      end

      def relative_source_file(class_name)
        return nil unless root && class_name.match?(CONSTANT_NAME)

        normalized = class_name.delete_prefix("::")
        source_file_from_autoload_paths(normalized) || source_file_from_loaded_constant(normalized)
      rescue StandardError
        nil
      end

      def source_file_from_autoload_paths(class_name)
        autoload_roots.each do |dir, namespace_prefix|
          relative_class =
            if namespace_prefix.nil?
              class_name
            elsif class_name.start_with?("#{namespace_prefix}::")
              class_name.delete_prefix("#{namespace_prefix}::")
            else
              next
            end

          candidate = File.join(dir, "#{ActiveSupport::Inflector.underscore(relative_class)}.rb")
          next unless File.file?(candidate)

          real = File.realpath(candidate)
          return real.delete_prefix("#{root}/") if real.start_with?("#{root}/")
        end

        nil
      end

      # Only inspects constants that are already loaded in memory; never triggers
      # autoloading or const_missing on untrusted class names from the database.
      def source_file_from_loaded_constant(class_name)
        parts = class_name.split("::")
        mod = Object

        parts[0..-2].each do |part|
          return nil if mod.autoload?(part)
          return nil unless mod.const_defined?(part, false)

          mod = mod.const_get(part, false)
          return nil unless mod.is_a?(Module)
        end

        leaf = parts.last
        return nil if mod.autoload?(leaf)
        return nil unless mod.const_defined?(leaf, false)

        location = mod.const_source_location(leaf)
        return nil unless location&.first

        file = File.realpath(location.first)
        file.delete_prefix("#{root}/") if file.start_with?("#{root}/")
      rescue SystemCallError
        nil
      end

      def autoload_roots
        @autoload_roots ||= begin
          roots = []

          if defined?(Rails) && Rails.respond_to?(:autoloaders) && Rails.autoloaders
            Rails.autoloaders.each do |loader|
              loader.dirs(namespaces: true).each do |dir, namespace|
                namespace_name = namespace == Object ? nil : namespace.name
                roots << [ dir.to_s, namespace_name ]
              end
            end
          end

          ActiveSupport::Dependencies.autoload_paths.each do |dir|
            roots << [ dir.to_s, nil ]
          end

          seen = {}
          roots.filter_map do |dir, namespace_name|
            real = File.realpath(dir)
            next unless real == root || real.start_with?("#{root}/")

            key = [ real, namespace_name ]
            next if seen[key]

            seen[key] = true
            key
          rescue SystemCallError
            nil
          end
        end
      end

      def build_rules(source)
        raw_rules = source.each_line.filter_map { |line| parse(line) }
        resolve_display_names(raw_rules)
      end

      def parse(line)
        return if line.match?(SECTION_HEADER)

        pattern, *rest = line.scan(/(?:\\.|\S)+/)
        return if pattern.nil? || pattern == "/" || pattern.start_with?("#", "\\#", "!")

        owners = rest.take_while { |token| !token.start_with?("#") }.uniq
        Rule.new(regexp_for(pattern), owners)
      end

      # Strip @org/ when unambiguous so chips stay concise, but preserve
      # distinguishing prefixes whenever two distinct owners share a short name
      # (e.g. @org-a/platform vs @org-b/platform, or @acme/alice vs @alice) or
      # collide with the synthetic "Unowned" label.
      def resolve_display_names(rules)
        raw_owners = rules.flat_map(&:owners).uniq
        by_short = raw_owners.group_by { |owner| short_name(owner) }

        labels = raw_owners.index_with do |owner|
          short = short_name(owner)
          candidate = by_short[short].size > 1 || short == OwnerFailures::UNOWNED ? owner.delete_prefix("@") : short
          candidate == OwnerFailures::UNOWNED ? owner : candidate
        end

        raw_owners.group_by { |owner| labels[owner] }.each_value do |colliding|
          next unless colliding.size > 1

          colliding.each { |owner| labels[owner] = owner }
        end

        rules.map { |rule| Rule.new(rule.regexp, rule.owners.map { |owner| labels.fetch(owner) }.uniq.freeze) }
      end

      def short_name(owner)
        return owner unless owner.start_with?("@")

        owner.delete_prefix("@").split("/").last.presence || owner
      end

      def regexp_for(pattern)
        trailing_slash = pattern.end_with?("/")
        trailing_double_star = pattern.end_with?("/**")
        anchored = pattern.chomp("/").include?("/")
        glob = pattern.sub(%r{(?:/\*\*)+/?\z}, "").delete_prefix("/").chomp("/")

        return /\A.*\z/ if glob.empty?

        direct_children_only = !trailing_slash && !trailing_double_star && (pattern == "/*" || glob.end_with?("/*"))
        descendants =
          if direct_children_only
            ""
          elsif trailing_slash || trailing_double_star
            "/.*"
          else
            "(?:/.*)?"
          end

        Regexp.new("\\A#{"(?:.*/)?" unless anchored}#{translate(glob)}#{descendants}\\z")
      end

      # `**` crosses directories only as a whole segment; elsewhere it is a `*`.
      def translate(glob)
        glob.gsub(%r{\\.?|(?<![^/])\*\*/|\*+|\?|[^*?\\]+}) do |token|
          case token
          when "**/" then "(?:.*/)?"
          when /\A\*/ then "[^/]*"
          when "?" then "[^/]"
          when /\A\\/ then Regexp.escape(token[1] || "\\")
          else Regexp.escape(token)
          end
        end
      end
  end
end
