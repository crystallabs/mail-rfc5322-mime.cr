module Mail
  # Bytes in a declared charset to a Crystal (UTF-8) string, as forgivingly as
  # possible: an unknown or missing charset is read as UTF-8 and invalid
  # sequences are replaced rather than raised on.
  module Charset
    UTF8_NAMES = %w[utf-8 utf8 us-ascii ascii]

    # Names seen in mail that iconv may not know.
    ALIASES = {
      "cp-1250"           => "windows-1250",
      "cp-1251"           => "windows-1251",
      "cp-1252"           => "windows-1252",
      "iso-8859-6-i"      => "iso-8859-6",
      "iso-8859-8-i"      => "iso-8859-8",
      "unicode-1-1-utf-7" => "utf-7",
      "x-euc-jp"          => "euc-jp",
      "x-gbk"             => "gbk",
      "x-mac-roman"       => "macintosh",
      "x-sjis"            => "shift_jis",
    }

    def self.decode(bytes : Bytes, charset : String?) : String
      name = normalize(charset)
      return scrub(String.new(bytes)) if name.nil? || UTF8_NAMES.includes?(name)
      transcode(bytes, name) || ALIASES[name]?.try { |known| transcode(bytes, known) } || scrub(String.new(bytes))
    end

    # `nil` when iconv does not know the charset.
    private def self.transcode(bytes : Bytes, name : String) : String?
      # iconv may let surrogates through, so its output is scrubbed too.
      scrub(String.new(bytes, name, invalid: :skip))
    rescue ArgumentError
      nil
    end

    # `String#scrub`, but much faster for a string that is valid already.
    def self.scrub(text : String) : String
      text.valid_encoding? ? text : text.scrub
    end

    # Strips the RFC 2231 language suffix (`utf-8*en`) and surrounding noise.
    def self.normalize(charset : String?) : String?
      return unless charset
      name = charset.split('*', 2).first.strip.strip('"').downcase
      # A comment, as in RFC 2045's own `charset=us-ascii (Plain text)`.
      name = name.partition('(').first.rstrip
      name.empty? ? nil : name
    end
  end
end
