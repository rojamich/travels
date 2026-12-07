# =============================================================================
# places.rb — fill in coordinates a place has already been given once
# =============================================================================
# Every trip and most posts carry a lat/lng so they can be pinned on a map.
# Those were typed by hand, one at a time, including for places already
# pinned on an earlier trip — Oslo has been looked up more than once.
#
# This reads _data/places.yml (name -> lat/lng) and fills the gap whenever a
# trip or post names a place it recognises but has no coordinates of its own.
#
# THE CACHE NEVER OVERRIDES
# Coordinates written on the trip or post always win. This only fills blanks,
# so a remembered value can't silently move a pin that was set deliberately.
# The one thing it does with an existing pin is COMPARE: if a pin sits more
# than 25km from the remembered position for the same name, that's reported
# as a possible typo — a digit dropped from a longitude moves a pin oceans
# away and looks perfectly normal in the front matter.
#
# WHAT IT DOESN'T DO
# There is no geocoding here. Nothing calls out to a maps API at build time:
# that would make builds depend on a third-party service being up, need a key
# in the environment, and quietly change pins when the service changed its
# mind. A place still has to be pinned by hand ONCE. After that it's known.
#
# SAYING WHICH ONE TO FIX
# "Pinned here, remembered there, one of them is wrong" was true and no help:
# the remembered half lives in _data/places.yml, which is not in the editor,
# so all she could see was the one half and a sentence about a second one she
# had no way to find. A pin that disagrees with the name it's filed under is
# nearly always the name or the pin on THAT trip or post — the Peru trip whose
# place was renamed "Lima, Peru" while its pin stayed on Cusco — so the report
# now says so in her terms:
#
#   - where the pin actually is, when it lands on a place the site already
#     knows ("…which is where the site has Cusco, Peru")
#   - which other trips and posts use the same name, and where they put it,
#     with a button to open each
#   - the two fixes, by the editor's own field names — and that emptying the
#     pin boxes fills in the remembered position by itself
#
# Only when the others all agree with THIS pin is the remembered position the
# likely culprit, and then it says plainly that the fix is outside the editor.
#
# Runs at priority :low, after country_data.rb and alongside content_audit.rb.
# =============================================================================
require "cgi"

module TravelBlog
  class Places < Jekyll::Generator
    safe true
    priority :low

    # How far a pin may sit from the remembered position before we call it a
    # mistake. Generous on purpose: a city-centre pin and an airport pin for
    # the same city are both legitimate and are usually well inside this.
    DRIFT_KM = 25.0

    def generate(site)
      @site     = site
      @names    = {}
      @places   = normalise(site.data["places"])
      @filled   = []
      @unknown  = []
      @drifted  = []
      @invalid  = []
      # name (lower case) -> every trip and post that pins it with its own
      # coordinates. Copies filled in from the cache don't count: they would
      # only ever agree with it.
      @pinned   = Hash.new { |h, k| h[k] = [] }

      return if @places.empty?

      (site.collections["trips"]&.docs || []).each { |doc| handle_trip(doc) }
      site.posts.docs.each { |doc| handle_post(doc) }

      site.data["place_problems"] = build_report
      log(site)
    end

    private

    def normalise(raw)
      out = {}
      return out unless raw.is_a?(Hash)
      raw.each do |name, v|
        next unless v.is_a?(Hash)
        lat = to_f(v["lat"])
        lng = to_f(v["lng"])
        next if lat.nil? || lng.nil?
        key = name.to_s.strip.downcase
        out[key] = [lat, lng]
        @names[key] = name.to_s.strip
      end
      out
    end

    def to_f(v)
      return nil if v.nil? || v.to_s.strip.empty?
      Float(v)
    rescue StandardError
      nil
    end

    def lookup(name)
      @places[name.to_s.strip.downcase]
    end

    # A trip pins itself with top-level lat/lng and names the place in
    # `location:`.
    def handle_trip(doc)
      name = doc.data["location"].to_s.strip
      return if name.empty?

      lat = to_f(doc.data["lat"])
      lng = to_f(doc.data["lng"])

      check(doc, :trip, name, lat, lng) do |coords|
        doc.data["lat"], doc.data["lng"] = coords
      end
    end

    # A post nests it: location: { name:, lat:, lng: }.
    def handle_post(doc)
      loc = doc.data["location"]
      return unless loc.is_a?(Hash)
      name = loc["name"].to_s.strip
      return if name.empty?

      lat = to_f(loc["lat"])
      lng = to_f(loc["lng"])

      check(doc, :post, name, lat, lng) do |coords|
        loc["lat"], loc["lng"] = coords
      end
    end

    # The same decision for both: fill a blank from the cache, or compare a
    # pin against it. The block writes the coordinates wherever that kind
    # keeps them.
    def check(doc, kind, name, lat, lng)
      known = lookup(name)
      item = { doc: doc, kind: kind, name: name }

      if lat.nil? || lng.nil?
        if known
          yield known
          @filled << item
        else
          @unknown << item
        end
      elsif !valid?(lat, lng)
        @invalid << item.merge(got: [lat, lng])
      else
        @pinned[name.downcase] << item.merge(got: [lat, lng])
        if known && distance_km([lat, lng], known) > DRIFT_KM
          @drifted << item.merge(got: [lat, lng], known: known)
        end
      end
    end

    # Latitude runs -90..90 and longitude -180..180. Anything outside that is
    # not a place, it is a typo — and Leaflet doesn't reject it, it just draws
    # the track off to infinity and back, which is what put a line straight
    # across the Africa map. That one was `lng: 182704`, a dropped decimal
    # point in 18.2704.
    def valid?(lat, lng)
      lat.between?(-90, 90) && lng.between?(-180, 180)
    end

    # Equirectangular approximation. Accurate to well under a kilometre at
    # these distances, and we're only deciding "is this pin plausible".
    def distance_km(a, b)
      mean_lat = (a[0] + b[0]) / 2 * Math::PI / 180
      dy = (a[0] - b[0]) * 111.0
      dx = (a[1] - b[1]) * 111.0 * Math.cos(mean_lat)
      Math.sqrt((dx * dx) + (dy * dy))
    end

    # Same "where||what||buttons" shape /admin-stats/ renders for the other
    # checks. The text is HTML — it is shown as-is on that page — so anything
    # that came from a title or a place name is escaped on the way in.
    def build_report
      rows = []
      @invalid.each do |item|
        lat, lng = item[:got]
        rows << row(item,
                    "is pinned at #{lat}, #{lng}, which is not a real coordinate " \
                    "(latitude is -90..90, longitude -180..180). The map draws a " \
                    "line straight across the world to reach it. Check " \
                    "#{fields(item)[:pin]} for a missing decimal point or minus sign.",
                    [edit(item)])
      end
      @unknown.each do |item|
        rows << row(item,
                    "names <strong>#{h(item[:name])}</strong> but has no map pin, " \
                    "and the site doesn't know that place yet, so it won't appear " \
                    "on any map. Fill in #{fields(item)[:pin]} — latlong.net " \
                    "will look them up from the name.",
                    [edit(item)])
      end
      @drifted.each { |item| rows << drift_row(item) }
      rows
    end

    # The one that needs explaining, because half of it is somewhere she
    # can't see. See SAYING WHICH ONE TO FIX at the top.
    def drift_row(item)
      name  = item[:name]
      got   = item[:got]
      known = item[:known]
      f     = fields(item)
      km    = distance_km(got, known).round
      own   = item[:kind] == :trip ? "this trip" : "this post"

      others = @pinned[name.downcase].reject { |o| o[:doc].equal?(item[:doc]) }
      with_known = others.select { |o| distance_km(o[:got], known) <= DRIFT_KM }
      with_this  = others.select { |o| distance_km(o[:got], got) <= DRIFT_KM }

      text = "#{f[:name_is]} <strong>#{h(name)}</strong>, but its map pin is " \
              "#{km}&nbsp;km from there"
      if (at = nearest_place(got, except: name))
        text << " — on the spot the site knows as <strong>#{h(at)}</strong>"
      end
      text << ". "

      if with_known.any?
        text << "#{titles(with_known)} also #{with_known.size == 1 ? 'says' : 'say'} " \
                "#{h(name)}, and #{with_known.size == 1 ? 'is' : 'are'} pinned " \
                "there (#{fmt(known)}). "
      else
        text << "The site remembers #{h(name)} at #{fmt(known)}. "
      end

      text << "<br><strong>To fix it, change one thing on #{own}:</strong> if the " \
              "pin is where you meant, change #{f[:name]} to match " \
              "#{at ? "(e.g. <em>#{h(at)}</em>, or just the country)" : "where the pin is"}; " \
              "if the name is right, empty #{f[:pin]} and the right position " \
              "for #{h(name)} fills itself in."

      if with_this.any?
        text << " <br>But #{titles(with_this)} " \
                "#{with_this.size == 1 ? 'is' : 'are'} pinned at the same spot as " \
                "#{own}. If they're all right, it's the remembered position that's " \
                "wrong — that lives in <code>_data/places.yml</code>, which isn't " \
                "in the editor."
      elsif with_known.empty?
        text << " (The remembered position is in <code>_data/places.yml</code>, " \
                "which isn't in the editor — this trip or post is the thing to change.)"
      end

      # One button when the fix is plainly here. The others only get buttons
      # when they might be the ones that are wrong — a row of buttons for a
      # one-box fix is how she ended up asking which one to press.
      buttons = [edit(item)] + with_this.map { |o| edit(o, title(o)) }
      row(item, text, buttons)
    end

    # The remembered place nearest a pin, if one is close enough to be the
    # same spot — what turns "572 km from Lima" into "on Cusco".
    def nearest_place(coords, except:)
      skip = except.to_s.strip.downcase
      best = nil
      @places.each do |key, pos|
        next if key == skip
        d = distance_km(coords, pos)
        best = [key, d] if d <= DRIFT_KM && (best.nil? || d < best[1])
      end
      best && @names[best[0]]
    end

    # What she is looking at in the editor, by the labels it uses.
    def fields(item)
      if item[:kind] == :trip
        { name_is: "Its <em>Location</em> says",
          name: "<em>Location</em>",
          pin: "the two <em>Map pin</em> boxes (Latitude and Longitude)" }
      else
        { name_is: "Its <em>Place name</em> says",
          name: "<em>Place name</em> (under Map pin location)",
          pin: "<em>Latitude</em> and <em>Longitude</em> (under Map pin location)" }
      end
    end

    def row(item, text, buttons)
      "#{h(title(item))}||#{text}||#{buttons.reject(&:empty?).join(' ')}"
    end

    def title(item)
      item[:doc].data["title"] || item[:doc].basename
    end

    def titles(items)
      names = items.map { |o| "<em>#{h(title(o))}</em>" }
      names.size <= 1 ? names.join : "#{names[0..-2].join(', ')} and #{names[-1]}"
    end

    def edit(item, label = nil)
      label ||= item[:kind] == :trip ? "Edit trip" : "Edit post"
      EditorLink.html(@site, item[:doc], label)
    end

    def h(text)
      CGI.escapeHTML(text.to_s)
    end

    def fmt(pair)
      format("%.4f, %.4f", pair[0], pair[1])
    end

    def log(site)
      Jekyll.logger.info "Places:", "#{@filled.size} coordinate(s) filled from cache, " \
                                    "#{@places.size} places remembered"
      problems = site.data["place_problems"]
      return if problems.empty?
      Jekyll.logger.warn "Places:", "#{problems.size} problem(s):"
      # The page gets the HTML and the buttons; the log gets the sentence.
      problems.each do |p|
        Jekyll.logger.warn "  -", CGI.unescapeHTML(p.split("||")[0, 2].join(": ")
                                                    .gsub(/<br\s*\/?>/, " ").gsub(/<[^>]+>/, ""))
      end
    end
  end
end
