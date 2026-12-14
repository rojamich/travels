# =============================================================================
# table_block.rb — Liquid tag for a simple table in a post
# =============================================================================
# Paired with the "📊 Table" editor component in admin/index.html. She fills
# in a small form, and Decap writes this into the post body:
#
#   {% table_block ENCODED_JSON %}
#
# The JSON holds three strings:
#
#   title  optional, shown above the table      "Temperatures this month"
#   rows   the table itself, one row per line   "City | High | Low"
#   note   optional, small print under it       "Daily averages, °C"
#
# HOW SHE TYPES A TABLE
#   One row per line, columns separated by a | (the key above Enter).
#   The first line is the column headings. Or she copies cells from Google
#   Sheets / Excel / Numbers and pastes them: those arrive separated by tabs,
#   which work too. A stray | at the start or end of a line, or a markdown
#   divider line like |---|---|, is ignored, so a table pasted from anywhere
#   markdown-ish still comes out right. Commas are NOT a separator, on
#   purpose: "12,400 steps" has to stay one cell.
#
# WHY A BLOCK AND NOT A MARKDOWN TABLE
#   Decap's rich-text editor has no table button and no table support, so a
#   hand-typed markdown table is at the mercy of how it round-trips through
#   rich text mode. A block is one opaque line the editor never touches, and
#   it gives her a form instead of pipe-and-dash syntax.
#
# The parsing here and the preview in admin/index.html (parseTableRows) must
# follow the same rules, or the editor preview and the page will disagree.
# =============================================================================

require "json"
require "uri"
require "cgi"

module Jekyll
  class TableBlockTag < Liquid::Tag
    # A divider cell from a markdown table: ---, :---, ---:, :---:
    DIVIDER_CELL = /\A:?-{2,}:?\z/
    # A cell that reads as a number, so its column lines up on the right:
    # "31", "-2", "12,400", "8.5 km", "21°C", "~15 mi", "+3%". Up to a short
    # unit after the digits; anything wordier is text.
    NUMERIC_CELL = /\A[~≈+\-−]?\d[\d.,]*\s?[^\s\d]{0,5}\z/

    def initialize(tag_name, markup, tokens)
      super
      @markup = markup.strip
    end

    def self.parse_rows(text)
      rows = text.to_s.split(/\r?\n/).map do |line|
        next nil if line.strip.empty?

        cells = line.include?("\t") ? line.split("\t", -1) : line.split("|", -1)
        cells = cells.map(&:strip)
        # "| a | b |" splits to ["", "a", "b", ""]: drop the edge blanks
        # only when the line really began / ended with a pipe.
        unless line.include?("\t")
          cells.shift if line.strip.start_with?("|")
          cells.pop if line.strip.end_with?("|") && !cells.empty?
        end
        next nil if cells.empty?
        next nil if cells.all? { |c| c.match?(DIVIDER_CELL) }

        cells
      end.compact

      width = rows.map(&:length).max || 0
      rows.map { |r| r + [""] * (width - r.length) }
    end

    def self.numeric_columns(body, width)
      (0...width).map do |i|
        cells = body.map { |r| r[i] }.reject(&:empty?)
        !cells.empty? && cells.all? { |c| c.match?(NUMERIC_CELL) }
      end
    end

    def render(_context)
      decoded =
        begin
          URI.decode_www_form_component(@markup)
        rescue StandardError
          @markup
        end

      data =
        begin
          JSON.parse(decoded)
        rescue StandardError => e
          return "<!-- table_block: failed to parse data: #{CGI.escapeHTML(e.message)} -->"
        end
      data = {} unless data.is_a?(Hash)

      rows = self.class.parse_rows(data["rows"])
      return "<!-- table_block: empty table -->" if rows.empty?

      head = rows.first
      body = rows.drop(1)
      numeric = self.class.numeric_columns(body, head.length)
      esc = ->(s) { CGI.escapeHTML(s.to_s) }
      cls = ->(i) { numeric[i] ? ' class="num"' : "" }

      title = data["title"].to_s.strip
      note = data["note"].to_s.strip

      html = +%(<figure class="post-table">)
      html << %(<figcaption class="post-table-title">#{esc.(title)}</figcaption>) unless title.empty?
      # The scroller lets a wide table slide sideways on a phone instead of
      # squashing every column; tabindex lets a keyboard user scroll it too.
      html << %(<div class="post-table-scroll" tabindex="0"><table>)
      html << "<thead><tr>"
      head.each_with_index { |c, i| html << %(<th scope="col"#{cls.(i)}>#{esc.(c)}</th>) }
      html << "</tr></thead>"
      unless body.empty?
        html << "<tbody>"
        body.each do |r|
          html << "<tr>"
          r.each_with_index do |c, i|
            # The first column names the row ("Madrid", "Day 3"), so it is a
            # row heading: bold on the page, and read as such by screen readers.
            html << (i.zero? ? %(<th scope="row"#{cls.(i)}>#{esc.(c)}</th>) : %(<td#{cls.(i)}>#{esc.(c)}</td>))
          end
          html << "</tr>"
        end
        html << "</tbody>"
      end
      html << "</table></div>"
      html << %(<p class="post-table-note">#{esc.(note)}</p>) unless note.empty?
      html << "</figure>"
      html
    end
  end
end

Liquid::Template.register_tag("table_block", Jekyll::TableBlockTag)
