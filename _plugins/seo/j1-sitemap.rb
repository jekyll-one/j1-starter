# ------------------------------------------------------------------------------
# ~/_plugins/j1-sitemap.rb
# Generate Sitemap Files of a site
#
# Product/Info:
# https://jekyll.one
#
# Copyright (C) 2022 Ben Balter and Contributors
# Copyright (C) 2023-2027 Juergen Adams
#
# J1 Template is licensed under the MIT License.
# See: https://github.com/jekyll-one-org/j1-template/blob/main/LICENSE
# ------------------------------------------------------------------------------
# frozen_string_literal: true
#
require "fileutils"
require "yaml"
require "date"

module Jekyll
  class J1Sitemap < Jekyll::Generator
    safe true
    priority :lowest

    # Main plugin action, called by Jekyll-core
    #
    def generate(site)
      @site = site

      @mode                             = site.config['environment']
      @template                         = site.config['theme']

      # Resolve config paths relative to the Jekyll source directory.
      # The original `File.dirname(__FILE__).sub('_plugins/seo', '')`
      # was a no-op (the segment '_plugins/seo' never appears in
      # __FILE__), which left @project_path pointing at _plugins
      # instead of the site root. `site.source` is authoritative.
      #
      @project_path                     = site.source
      @plugin_data_path                 = File.join(@project_path, site.config['data_dir'])
      @module_config_path               = File.join(@plugin_data_path, 'plugins')

      # Safely load default + user settings. Replaces the original
      # `YAML::load(File.open(...))` calls which leaked file handles,
      # used the unsafe loader, and crashed on a missing file.
      #
      default_yaml                      = load_yaml(File.join(@module_config_path, 'defaults', 'sitemap.yml'))
      user_yaml                         = load_yaml(File.join(@module_config_path, 'sitemap.yml'))

      @module_config_default_settings   = default_yaml['defaults'] || {}
      @module_config_user_settings      = user_yaml['settings']    || {}

      # Non-destructive merge: user settings override defaults without
      # mutating the loaded defaults hash (the original used `merge!`).
      #
      @module_config                    = @module_config_default_settings.merge(@module_config_user_settings)

      @template_source_folder           = File.join(@project_path, @module_config['template_source_folder'].to_s)
      @robots_theme_name                = @module_config['robots_theme_name']
      @sitemap_theme_name               = @module_config['sitemap_theme_name']

      # Resolve the list of file extensions to include in the sitemap.
      # Configurable via `includedFileExtensions` in sitemap.yml; falls
      # back to DEFAULT_INCLUDED_EXTENSIONS when the key is missing,
      # nil, or empty. Each entry is normalized so users may write
      # either ".html" or "html" (defaults).
      #
      @included_file_extensions         = normalize_extensions(@module_config['includedFileExtensions'])
      @included_file_extensions         = DEFAULT_INCLUDED_EXTENSIONS if @included_file_extensions.empty?

      # Extend sitemap plugin config for excludes #1
      # ------------------------------------------------------------------------
      # Resolve the list of files and folders to be ignored. Configurable
      # via `exclude` in sitemap.yml. An empty or missing list excludes
      # nothing. As for `includedFileExtensions`, a list given in the
      # user settings REPLACES the default list.
      #
      @exclude_patterns                 = normalize_excludes(@module_config['exclude'])

      @robots_source_path             ||= File.expand_path @robots_theme_name.to_s,  @template_source_folder
      @sitemap_source_path            ||= File.expand_path @sitemap_theme_name.to_s, @template_source_folder

      if plugin_disabled?
        Jekyll.logger.info "J1 Sitemap:", "disabled"
        return
      else
        Jekyll.logger.info "J1 Sitemap:", "enabled"
        Jekyll.logger.info "J1 Sitemap:", "generate sitemap files"
      end

      # Extend sitemap plugin config for excludes #1
      # Must run before the sitemap page is added and rendered.
      #
      exclude_pages_and_documents

      @site.pages << sitemap unless file_exists?("sitemap.xml")
      @site.pages << robots  unless file_exists?("robots.txt")
    end

    private

    # Fallback list used only when sitemap.yml does not provide
    # `includedFileExtensions`. Renamed from INCLUDED_EXTENSIONS to
    # make the "default / fallback" role explicit at the call site.
    #
    DEFAULT_INCLUDED_EXTENSIONS = %w(
      .htm
      .html
    ).freeze

    # Returns the plugin's config or an empty hash if not set
    #
    def config
      @config ||= @module_config || {}
    end

    # Plugin is enabled when config['enabled'] is truthy. The original
    # used a 5-line if/else/return; the negated boolean read is clearer
    # and fails safe (missing config => disabled).
    #
    def plugin_disabled?
      !config['enabled']
    end

    # Safely load a YAML config file. Returns an empty hash if the file
    # is missing or cannot be parsed.
    #
    def load_yaml(path)
      return {} unless File.exist?(path)

      YAML.safe_load(
        File.read(path),
        permitted_classes: [Symbol, Date, Time],
        aliases: true
      ) || {}
    rescue StandardError => e
      Jekyll.logger.warn 'J1 Sitemap:', "failed to read #{path}: #{e.message}"
      {}
    end

    # Normalize a list of file extensions read from YAML config.
    # Accepts nil, a single string, or an array; returns a frozen
    # array of lowercase, dot-prefixed strings. Blank and non-string
    # entries are dropped, so a malformed YAML list cannot poison the
    # extension comparison performed in `static_files`.
    #
    def normalize_extensions(value)
      Array(value)
        .map  { |ext| ext.to_s.strip }
        .reject(&:empty?)
        .map  { |ext| ext.start_with?('.') ? ext.downcase : ".#{ext.downcase}" }
        .uniq
        .freeze
    end

    # Extend sitemap plugin config for excludes #1
    # --------------------------------------------------------------------------
    # Normalize the `exclude` list read from YAML config. Accepts nil, a
    # single string, or an array. Blank entries and trailing slashes are
    # dropped, a lone "/" is ignored (it would exclude the whole site).
    #
    def normalize_excludes(value)
      Array(value)
        .map  { |entry| entry.to_s.strip.sub(%r!/+\z!, '') }
        .reject(&:empty?)
        .uniq
        .freeze
    end

    # Extend sitemap plugin config for excludes #1
    # --------------------------------------------------------------------------
    # Check a site path (relative to the site root) against `exclude`:
    #
    #   1. An entry WITHOUT a slash (log, '*.pdf') is compared with every
    #      single file and folder name of the path, on any level. Whole
    #      names are compared: 'log' does not match 'blog'.
    #   2. An entry WITH a slash ('/assets/theme/j1/modules') starts at
    #      the site root and matches that file, or that folder including
    #      everything below.
    #
    # Wildcards are supported for both. The comparison is
    # case-insensitive, as it is for the file extensions.
    #
    EXCLUDE_MATCH_FLAGS = File::FNM_PATHNAME | File::FNM_DOTMATCH | File::FNM_CASEFOLD

    def excluded_path?(path)
      segments = path.to_s.split('/').reject(&:empty?)
      parents  = segments.each_index.map { |i| segments[0..i].join('/') }

      @exclude_patterns.any? do |pattern|
        candidates = pattern.include?('/') ? parents : segments
        glob       = pattern.sub(%r!\A/+!, '')
        candidates.any? { |candidate| File.fnmatch?(glob, candidate, EXCLUDE_MATCH_FLAGS) }
      end
    end

    # Extend sitemap plugin config for excludes #1
    # --------------------------------------------------------------------------
    # Both the source path and the URL are checked, because they differ
    # for pages and posts (permalinks).
    #
    def excluded?(item)
      return false if @exclude_patterns.empty?

      excluded_path?(item.relative_path) || excluded_path?(item.url)
    end

    # Extend sitemap plugin config for excludes #1
    # --------------------------------------------------------------------------
    # Pages and collection documents (posts) are read by the sitemap
    # template directly from `site`, not from this plugin. They are
    # excluded by the same flag that is used for the FRONT MATTER
    # defaults in _config.yml: `sitemap: false`.
    #
    def exclude_pages_and_documents
      (@site.pages + @site.documents).each do |item|
        item.data['sitemap'] = false if excluded?(item)
      end
    end

    # Matches all whitespace that follows
    #
    #   1. A '>' followed by a newline or
    #   2. A '}' which closes a Liquid tag
    #
    # We will strip all of this whitespace to minify the template.
    #
    MINIFY_REGEX = %r!(?<=>\n|})\s+!.freeze

    # Array of all non-jekyll site files whose extension is in the
    # configured include list (`includedFileExtensions` from
    # sitemap.yml). The comparison is case-insensitive, matching the
    # normalization applied in `normalize_extensions`.
    #
    # Extend sitemap plugin config for excludes #1
    # --------------------------------------------------------------------------
    # NOTE: `site.static_files` contains the files of the project AND all
    # assets of the theme gem (Jekyll::ThemeAssetsReader). That is why
    # files are listed that do not exist in the project folder. The
    # setting `exclude` in _config.yml has no effect on theme assets.
    #
    def static_files
      # Original (deprecated, preserved for reference):
      # @site.static_files.select { |file| @included_file_extensions.include?(file.extname.to_s.downcase) }
      @site.static_files.select do |file|
        @included_file_extensions.include?(file.extname.to_s.downcase) && !excluded?(file)
      end
    end

    # Removed the `source_path` and `destination_path` private helpers -
    # neither was referenced anywhere in the plugin. The actual paths
    # are resolved via `@sitemap_source_path` / `@robots_source_path`
    # from the merged config.
    #
    def sitemap
      site_map                      = PageWithoutAFile.new(@site, @template_source_folder, "", @sitemap_theme_name)
      site_map.content              = File.read(@sitemap_source_path).gsub(MINIFY_REGEX, "")
      site_map.data["layout"]       = nil
      site_map.data["static_files"] = static_files.map(&:to_liquid)
      site_map.data["xsl"]          = file_exists?("sitemap.xsl")
      site_map
    end

    def robots
      robots                        = PageWithoutAFile.new(@site, @template_source_folder, "", "robots.txt")
      robots.content                = File.read(@robots_source_path)
      robots.data["layout"]         = nil
      robots
    end

    # Checks if a file already exists in the site source
    #
    def file_exists?(file_path)
      pages_and_files.any? { |p| p.url == "/#{file_path}" }
    end

    def pages_and_files
      @pages_and_files ||= @site.pages + @site.static_files
    end
  end
end

module Jekyll
  class PageWithoutAFile < Page
    # rubocop:disable Naming/MemoizedInstanceVariableName
    def read_yaml(*)
      @data ||= {}
    end
    # rubocop:enable Naming/MemoizedInstanceVariableName
  end
end
