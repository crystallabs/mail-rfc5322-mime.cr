module Mail
  # The RFC 5322 date-time, `Wed, 23 Sep 2026 16:46:49 +0200`.
  module Date
    FORMAT = Time::Format.new("%a, %d %b %Y %H:%M:%S %z")

    def self.format(time : Time) : String
      FORMAT.format(time)
    end

    MONTHS = %w[jan feb mar apr may jun jul aug sep oct nov dec]

    # The obsolete zone names of RFC 5322 §4.3, in hours; any other name
    # counts as UTC, as it prescribes.
    ZONES = {"EST" => -5, "EDT" => -4, "CST" => -6, "CDT" => -5, "MST" => -7, "MDT" => -6, "PST" => -8, "PDT" => -7}

    PATTERN = /\A(?:\p{L}+\.?,? ?)?(\d{1,2})[ -]([a-z]{3})[a-z]*\.?[ -](\d{2,4}),? (\d{1,2}):(\d{1,2})(?::(\d{1,2}))?(?: ?([+-])(\d{2}):?(\d{2})| ([a-z]+))?/i

    # Parses the common real-world spellings; `nil` when none fits. A trailing
    # comment such as `(CEST)`, a missing weekday, missing seconds, a missing
    # or named zone and an obsolete two- or three-digit year are tolerated.
    def self.parse(text : String?) : Time?
      return unless text
      cleaned = text.gsub(/\([^)]*\)/, "").strip.gsub(/\s+/, " ")
      return if cleaned.empty?
      return Time.parse_rfc3339(cleaned) unless match = PATTERN.match(cleaned)
      return unless month = MONTHS.index(match[2].downcase)

      # Time has no leap seconds.
      second = match[6]?.try(&.to_i) || 0
      second = 59 if second == 60
      Time.local(full_year(match[3].to_i), month + 1, match[1].to_i, match[4].to_i, match[5].to_i, second, location: zone(match))
    rescue Time::Format::Error | ArgumentError | Time::Location::InvalidTimezoneOffsetError
      # A date that does not exist, such as 31 Feb, raises ArgumentError.
      nil
    end

    # RFC 5322 §4.3: a two-digit year below 50 is in the 2000s, any other
    # year below 1000 is in the 1900s.
    private def self.full_year(year : Int32) : Int32
      return year if year >= 1000
      year + (year < 50 ? 2000 : 1900)
    end

    private def self.zone(match : Regex::MatchData) : Time::Location
      if sign = match[7]?
        offset = match[8].to_i * 3600 + match[9].to_i * 60
        Time::Location.fixed(sign == "-" ? -offset : offset)
      elsif hours = match[10]?.try { |name| ZONES[name.upcase]? }
        Time::Location.fixed(hours * 3600)
      else
        Time::Location::UTC
      end
    end
  end
end
