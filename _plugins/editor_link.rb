# =============================================================================
# editor_link.rb — "take me to the editor for this"
# =============================================================================
# /admin-stats/ is a list of things to fix, and every one of them is fixed in
# the editor. Telling her "Editor → Site Settings → Leaderboard" and leaving
# her to find it is one more step than it needs to be; a link that opens the
# right entry is none.
#
# So this turns a file in the repo into the editor's own address for it:
#
#   _posts/2025-08-29-flaner-historic-lima.md
#     → /admin/#/collections/posts/entries/2025-08-29-flaner-historic-lima
#   _data/records.yml
#     → /admin/#/collections/site-config/entries/records
#
# READ FROM admin/config.yml, NOT TYPED HERE
# The editor's collections and their names live in admin/config.yml. Copying
# them here would be a second list to keep in step, and the day a collection
# was renamed every link would quietly land on "entry not found". Reading the
# file means the links can only ever point where the editor actually is — and
# a file the editor doesn't edit (countries.yml, places.yml) gets no link at
# all, rather than one that goes nowhere.
#
# DRAFTS
# The editor works in drafts (publish_mode: editorial_workflow). Opening an
# entry that has an unpublished draft opens the draft, so a link from here
# never sends her back to an older copy of something she has already changed.
#
# USED BY
#   Ruby:   TravelBlog::EditorLink.html(site, doc_or_path, "Edit trip")
#           — content_audit.rb and places.rb, for their /admin-stats/ rows
#   Liquid: {{ post | editor_link: "Edit post" }}
#           {{ "_data/records.yml" | editor_link: "Open Leaderboard" }}
#           {{ post | editor_url }}       the bare address, or "" if none
#
# A path the editor doesn't know gives "" from both filters, so a template can
# use them unconditionally.
# =============================================================================
require "cgi"
require "erb"
require "yaml"

module TravelBlog
  module EditorLink
    CONFIG = File.join("admin", "config.yml")

    # Long titles make long buttons. Long enough to tell posts apart, short
    # enough that three of them still fit on a line.
    MAX_LABEL = 40

    class << self
      # The editor's address for a document or a repo-relative path, or nil
      # when the editor doesn't edit that file.
      def url(site, thing)
        rel = relative_path(site, thing)
        return nil if rel.nil? || rel.empty?

        routes = routes_for(site)
        base = "#{site.config['baseurl']}/admin/#/collections"

        if (file = routes[:files][rel])
          collection, entry = file
          return "#{base}/#{collection}/entries/#{entry}"
        end

        routes[:folders].each do |folder, collection|
          prefix = "#{folder}/"
          next unless rel.start_with?(prefix)
          # The editor names a folder entry by its filename without the
          # extension. Percent-encoded, because some of those filenames carry
          # emoji and curly quotes — the editor decodes it on arrival.
          slug = rel.delete_prefix(prefix).sub(/\.[^.\/]+\z/, "")
          return "#{base}/#{collection}/entries/#{ERB::Util.url_encode(slug)}"
        end

        nil
      end

      # A small "✏️ label" button that opens the editor in a new tab — a new
      # tab so the list she is working through stays where she left it.
      def html(site, thing, label)
        u = url(site, thing)
        return "" if u.nil?
        text = label.to_s.strip
        text = "#{text[0, MAX_LABEL - 1].rstrip}…" if text.length > MAX_LABEL
        %(<a class="edit-link" href="#{CGI.escapeHTML(u)}" target="_blank" ) +
          %(rel="noopener" title="Open in the editor (new tab)">✏️ #{CGI.escapeHTML(text)}</a>)
      end

      private

      def relative_path(site, thing)
        rel =
          if thing.respond_to?(:relative_path)
            thing.relative_path
          elsif thing.is_a?(Jekyll::Drops::Drop)
            thing["relative_path"]
          else
            thing
          end
        return nil if rel.nil?
        rel = rel.to_s.tr("\\", "/")
        source = site.source.to_s.tr("\\", "/")
        rel = rel.delete_prefix("#{source}/") if rel.start_with?("#{source}/")
        rel.sub(%r{\A/+}, "")
      end

      # Parsed once per change to admin/config.yml rather than once per link:
      # /admin-stats/ asks for dozens.
      def routes_for(site)
        file = site.in_source_dir(CONFIG)
        stamp = File.file?(file) ? File.mtime(file) : nil
        @routes ||= {}
        cached = @routes[file]
        return cached[:routes] if cached && cached[:stamp] == stamp
        routes = load_routes(file)
        @routes[file] = { stamp: stamp, routes: routes }
        routes
      end

      def load_routes(file)
        out = { files: {}, folders: {} }
        return out unless File.file?(file)

        data = YAML.safe_load(File.read(file, encoding: "UTF-8"), aliases: true)
        Array(data.is_a?(Hash) ? data["collections"] : nil).each do |c|
          next unless c.is_a?(Hash) && c["name"]
          if c["folder"]
            out[:folders][c["folder"].to_s.sub(%r{\A/+}, "").sub(%r{/+\z}, "")] = c["name"].to_s
          end
          Array(c["files"]).each do |f|
            next unless f.is_a?(Hash) && f["file"] && f["name"]
            out[:files][f["file"].to_s.sub(%r{\A/+}, "")] = [c["name"].to_s, f["name"].to_s]
          end
        end
        out
      rescue StandardError => e
        # A broken config.yml breaks the editor too, and that is where it
        # will be noticed. Here it only costs the links, never the build.
        Jekyll.logger.warn "Editor links:", "couldn't read #{CONFIG} (#{e.class}) — no editor links this build"
        { files: {}, folders: {} }
      end
    end
  end
end

module Jekyll
  module EditorLinkFilter
    def editor_url(input)
      TravelBlog::EditorLink.url(@context.registers[:site], input) || ""
    end

    def editor_link(input, label = "Edit")
      TravelBlog::EditorLink.html(@context.registers[:site], input, label)
    end
  end
end

Liquid::Template.register_filter(Jekyll::EditorLinkFilter)
