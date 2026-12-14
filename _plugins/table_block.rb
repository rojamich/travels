# =============================================================================
# table_block.rb — tables in a post, however they get there
# =============================================================================
# A table can reach a post in two ways. Both come out of the one renderer
# below, so every table on the site looks the same.
#
# 1. THE "📊 Table" BUTTON in the editor (admin/index.html). She fills in a
#    grid of boxes, or pastes a table into it, and Decap writes one line into
#    the post body:
#
#        {% table_block ENCODED_JSON %}
#
#    The JSON holds three strings:
#
#      title  optional, shown above the table      "How the weather changes"
#      rows   the cells, first row = headings      (see below)
#      note   optional, small print under it       "Daily averages"
#
#    rows is what the grid wrote: the JSON text of an array of rows, each an
#    array of cell strings — a string rather than a real array because
#    Decap's editor components handle plain strings reliably. A block written
#    before the grid existed may hold plain text instead, one row per line,
#    cells split by tabs (pasted from a spreadsheet) or by | (markdown style).
#    Both are read.
#
# 2. A TABLE PASTED STRAIGHT INTO THE TEXT. A markdown table from ChatGPT or a
#    website, pasted into the rich-text editor, gets saved as
#
#        \| Location | Month | High |
#
#        \| :--- | :--- | :--- |
#
#        \| **Granada** | December | 13°C |
#
#    — the editor escapes the first | and puts a blank line between rows, so
#    the page would show rows of | characters. The hook at the bottom finds
#    runs of lines like that and puts the same table in their place. A
#    markdown table typed by hand in Markdown mode is caught too.
#
# Empty rows and empty columns are dropped: the grid always saves every box,
# including the blank row she added and never typed in.
#
# The editor preview (admin/index.html, toPreview of the "table" component)
# copies this look in miniature. Keep the two roughly in step.
# =============================================================================

require "json"
require "uri"
require "cgi"

module TravelBlog
  module Tables
    # A divider cell from a markdown table: ---, :---, ---:, :---:
    DIVIDER_CELL = /\A:?-{2,}:?\z/
    # A cell that reads as a number, so its column lines up on the right:
    # "31", "-2", "12,400", "8.5 km", "21°C", "~15 mi", "+3%". Up to a short
    # unit after the digits; anything wordier is text.
    NUMERIC_CELL = /\A[~≈+\-−]?\d[\d.,]*\s?[^\s\d]{0,5}\z/

    module_function

    # Whatever the block's "rows" holds -> array of rows of cell strings.
    def parse_rows(value)
      return clean(value) if value.is_a?(Array)

      text = value.to_s
      if text.lstrip.start_with?("[")
        begin
          data = JSON.parse(text)
          return clean(data) if data.is_a?(Array)
        rescue JSON::ParserError
          # not the grid's JSON after all: read it as typed text
        end
      end
      clean(parse_text(text))
    end

    # One row per line. Tabs win if any line has one (a paste from a
    # spreadsheet); otherwise cells are split on | the markdown way. Commas
    # are NOT a separator, on purpose: "12,400 steps" has to stay one cell.
    def parse_text(text)
      lines = text.to_s.split(/\r?\n/)
      tabbed = lines.any? { |l| l.include?("\t") }
      lines.map { |l| tabbed ? l.split("\t", -1) : split_pipes(l) }
    end

    # "| a | b |" -> ["a", "b"]. A \| inside a cell is a literal pipe; a \|
    # at the very start is how the rich-text editor saves a leading pipe.
    def split_pipes(line)
      s = line.strip.sub(/\A\\?\|/, "").sub(/(?<!\\)\|\z/, "")
      s.split(/(?<!\\)\|/, -1).map { |c| unescape(c) }
    end

    # Undo the backslashes the rich-text editor adds in front of markdown
    # punctuation: \*\*Granada\*\* -> **Granada**.
    def unescape(s)
      s.gsub(/\\([\\`*_{}\[\]()#+\-.!|<>~])/, '\1')
    end

    # Trim every cell, drop divider rows, empty rows and empty columns, and
    # pad the rest to one width.
    def clean(rows)
      rows = rows.map { |r| Array(r).map { |c| c.to_s.gsub(/\s+/, " ").strip } }
      rows = rows.reject { |r| r.all?(&:empty?) }
      rows = rows.reject { |r| r.all? { |c| c.match?(DIVIDER_CELL) || c.empty? } }
      width = rows.map(&:length).max || 0
      rows = rows.map { |r| r + [""] * (width - r.length) }
      keep = (0...width).select { |i| rows.any? { |r| !r[i].empty? } }
      rows.map { |r| keep.map { |i| r[i] } }
    end

    # The first column is never one: it names the rows ("Day 1"), and row
    # names read best on the left even when they are numbers.
    def numeric_columns(body, width)
      (0...width).map do |i|
        next false if i.zero?

        cells = body.map { |r| r[i] }.reject(&:empty?)
        !cells.empty? && cells.all? { |c| plain(c).match?(NUMERIC_CELL) }
      end
    end

    # Wrapping. A short value ("13°C / 55°F", "December (Now)") stays on one
    # line, so it never breaks in half; anything longer may wrap, and that is
    # what lets a five-column table fit a laptop screen. A column with a
    # sentence in it ("Crisp sunny days, near-freezing nights") keeps a
    # sensible width rather than being squeezed into a tall thin strip.
    SHORT_CELL = 14
    LONG_CELL = 24

    def long_columns(rows, width)
      (0...width).map { |i| rows.drop(1).any? { |r| plain(r[i]).length > LONG_CELL } }
    end

    # The cell's text without the ** of bold, for deciding what it looks like.
    def plain(s)
      s.gsub(/\*\*(.+?)\*\*/, '\1')
    end

    # Escaped text, with **bold** kept as bold. Braces are escaped as well:
    # a pasted table is swapped in BEFORE Liquid runs, and a cell that said
    # {{ or {% would otherwise be read as template code.
    def cell(s)
      CGI.escapeHTML(s.to_s)
         .gsub(/\*\*(.+?)\*\*/, '<strong>\1</strong>')
         .gsub("{", "&#123;").gsub("}", "&#125;")
    end

    def html(rows, title: "", note: "")
      return "" if rows.empty?

      head = rows.first
      body = rows.drop(1)
      numeric = numeric_columns(body, head.length)
      long = long_columns(rows, head.length)
      cls = lambda do |i, text = nil|
        names = [("num" if numeric[i]), ("long" if long[i]),
                 ("nw" if text && plain(text).length <= SHORT_CELL)].compact
        names.empty? ? "" : %( class="#{names.join(' ')}")
      end
      title = title.to_s.strip
      note = note.to_s.strip

      out = +%(<figure class="post-table">)
      out << %(<figcaption class="post-table-title">#{cell(title)}</figcaption>) unless title.empty?
      # The scroller lets a wide table slide sideways on a phone instead of
      # squashing every column; tabindex lets a keyboard user scroll it too.
      out << %(<div class="post-table-scroll" tabindex="0"><table>)
      out << "<thead><tr>"
      head.each_with_index { |c, i| out << %(<th scope="col"#{cls.(i)}>#{cell(c)}</th>) }
      out << "</tr></thead>"
      unless body.empty?
        out << "<tbody>"
        body.each do |r|
          out << "<tr>"
          r.each_with_index do |c, i|
            # The first column names the row ("Granada", "Day 3"), so it is a
            # row heading: bold on the page, and read as one by screen readers.
            out << (i.zero? ? %(<th scope="row"#{cls.(i, c)}>#{cell(c)}</th>) : %(<td#{cls.(i, c)}>#{cell(c)}</td>))
          end
          out << "</tr>"
        end
        out << "</tbody>"
      end
      out << "</table></div>"
      out << %(<p class="post-table-note">#{cell(note)}</p>) unless note.empty?
      out << "</figure>"
    end
  end

  # ---------------------------------------------------------------------------
  # Tables pasted straight into the text (way 2 above)
  # ---------------------------------------------------------------------------
  module PastedTables
    # A line that starts and ends with a pipe; the first may be escaped.
    ROW   = /\A[ \t]{0,3}\\?\|.*\|[ \t]*\z/
    FENCE = /\A[ \t]{0,3}(```|~~~)/

    class << self
      attr_accessor :count
    end
    self.count = 0

    module_function

    # Returns the content with every pasted table replaced, or the very same
    # string object when there was nothing to do.
    def fix(content)
      return content unless content.include?("|")

      lines = content.split("\n", -1)
      out = []
      changed = false
      fenced = false
      i = 0
      while i < lines.length
        bare = lines[i].chomp("\r")
        if bare.match?(FENCE)
          fenced = !fenced
        elsif !fenced && bare.match?(ROW)
          rows, last = gather(lines, i)
          if table?(rows)
            out << "" << Tables.html(Tables.clean(rows)) << ""
            changed = true
            self.count += 1
            i = last + 1
            next
          end
        end
        out << lines[i]
        i += 1
      end
      changed ? out.join("\n") : content
    end

    # The run of row lines starting at i. Blank lines in between are allowed,
    # since the rich-text editor puts one after every row.
    def gather(lines, i)
      rows = []
      last = i
      j = i
      while j < lines.length
        bare = lines[j].chomp("\r")
        if bare.match?(ROW)
          rows << Tables.split_pipes(bare)
          last = j
        elsif !bare.strip.empty?
          break
        end
        j += 1
      end
      [rows, last]
    end

    # Two rows or more, and either a markdown divider row or every row the
    # same width — enough that a stray line with pipes in it is left alone.
    def table?(rows)
      return false if rows.length < 2

      divider = rows.any? { |r| !r.empty? && r.all? { |c| c.strip.match?(Tables::DIVIDER_CELL) } }
      widths = rows.map(&:length).uniq
      divider || (widths.length == 1 && widths.first >= 2)
    end
  end
end

module Jekyll
  class TableBlockTag < Liquid::Tag
    def initialize(tag_name, markup, tokens)
      super
      @markup = markup.strip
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

      rows = TravelBlog::Tables.parse_rows(data["rows"])
      return "<!-- table_block: empty table -->" if rows.empty?

      TravelBlog::Tables.html(rows, title: data["title"], note: data["note"])
    end
  end
end

Liquid::Template.register_tag("table_block", Jekyll::TableBlockTag)

Jekyll::Hooks.register :documents, :pre_render do |doc, _payload|
  next unless %w[.md .markdown].include?(doc.extname.to_s.downcase)

  fixed = TravelBlog::PastedTables.fix(doc.content.to_s)
  doc.content = fixed unless fixed.equal?(doc.content)
end

Jekyll::Hooks.register :site, :post_render do |_site|
  n = TravelBlog::PastedTables.count
  Jekyll.logger.info "Tables:", "#{n} pasted table(s) tidied into proper tables" if n.positive?
  TravelBlog::PastedTables.count = 0
end
