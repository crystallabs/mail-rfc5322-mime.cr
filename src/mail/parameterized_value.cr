module Mail
  # A header value of the form `value; name=param; name="quoted"`, as used by
  # Content-Type and Content-Disposition. Parameter names are case-insensitive
  # and kept lowercase. RFC 2231 continuations (`name*0*=`) and charset-tagged
  # values (`name*=utf-8''%E2%82%AC`) are decoded on read and produced on write
  # for non-ASCII values.
  class ParameterizedValue
    TSPECIALS = "()<>@,;:\\\"/[]?="

    getter value : String
    getter params : Hash(String, String)

    def initialize(@value, @params = {} of String => String)
    end

    def self.parse(text : String) : self
      pieces = split_on_semicolons(text)
      value = pieces.shift?.try(&.strip) || ""

      sections = {} of String => Array({Int32, Bool, String})
      forms = {} of String => Int32
      pieces.each do |piece|
        next unless section = parse_section(piece)
        name, index, extended, raw = section
        # `name*=` beats `name*0=`, which beats the plain `name=` that writers
        # add as a fallback for old readers.
        form = index ? 1 : (extended ? 2 : 0)
        known = forms[name]?
        next if known && known > form
        sections[name] = [] of {Int32, Bool, String} if known != form
        forms[name] = form
        sections[name] << {index || 0, extended, raw}
      end

      params = {} of String => String
      sections.each do |name, parts|
        # A repeated parameter (or section) is a mistake; the first one wins,
        # as the sort is stable.
        parts.sort_by!(&.[0]).uniq!(&.[0]) if parts.size > 1
        params[name] = decode_sections(parts)
      end
      new(value, params)
    end

    def [](name : String) : String?
      params[name.downcase]?
    end

    def []=(name : String, param : String?) : String?
      if param
        params[name.downcase] = param
      else
        params.delete(name.downcase)
      end
      param
    end

    def to_s(io : IO) : Nil
      io << value
      params.each do |name, param|
        io << "; "
        if param.ascii_only?
          io << name << '=' << self.class.quote_if_needed(param)
        else
          io << name << "*=utf-8''" << URI.encode_path_segment(param)
        end
      end
    end

    def_equals_and_hash value, params

    # Also quotes the characters special to RFC 2231: they are legal in a
    # token, but some readers (Python's email, for one) trip over them.
    def self.quote_if_needed(text : String) : String
      return text unless text.empty? || text.each_char.any? { |char| char.ascii_whitespace? || TSPECIALS.includes?(char) || char.in?('\'', '*', '%') || char.ord < 32 }
      "\"#{text.gsub(/(["\\])/) { "\\#{$1}" }}\""
    end

    # One `name=value` piece as its name, RFC 2231 section index if it has
    # one, whether it is an extended (`name*=`) value, and the raw value; `nil`
    # for a piece with no `=`.
    private def self.parse_section(piece : String) : {String, Int32?, Bool, String}?
      name, separator, raw = piece.partition('=')
      return if separator.empty?
      name = name.strip.downcase
      raw = raw.strip
      extended = name.ends_with?('*')
      name = name.rchop('*') if extended
      index = nil
      if (star = name.index('*')) && (number = name[star + 1..].to_i?) && number >= 0
        index = number
        name = name[0, star]
      end
      raw = unquote(raw) unless extended
      {name, index, extended, raw}
    end

    # Joins the sections of one parameter. Only the first may carry the
    # charset. Neighbouring extended sections are decoded together, as a
    # multi-byte character may be split across them.
    private def self.decode_sections(sections : Array({Int32, Bool, String})) : String
      charset = nil
      _, extended, raw = sections.first
      return raw if sections.size == 1 && !extended
      if extended && (first = raw.index('\'')) && (second = raw.index('\'', first + 1))
        charset = raw[0, first]
        sections[0] = {0, true, raw[second + 1..]}
      end

      String.build do |io|
        sections.chunk_while { |a, b| a[1] == b[1] }.each do |run|
          joined = run.join(&.[2])
          io << (run.first[1] ? Charset.decode(URI.decode(joined).to_slice, charset || "utf-8") : joined)
        end
      end
    end

    # Splits on `;` outside quotes, honouring backslash escapes.
    private def self.split_on_semicolons(text : String) : Array(String)
      pieces = [] of String
      current = String::Builder.new
      quoted = false
      escaped = false
      text.each_char do |char|
        if escaped
          current << char
          escaped = false
        elsif char == '\\' && quoted
          current << char
          escaped = true
        elsif char == '"'
          quoted = !quoted
          current << char
        elsif char == ';' && !quoted
          pieces << current.to_s
          current = String::Builder.new
        else
          current << char
        end
      end
      pieces << current.to_s
      pieces
    end

    # The content of a quoted string. Whatever follows the closing quote, such
    # as a comment, is dropped, and a missing closing quote is tolerated.
    private def self.unquote(text : String) : String
      return text unless text.starts_with?('"')
      String.build(text.bytesize) do |io|
        escaped = false
        text.each_char.skip(1).each do |char|
          if escaped
            io << char
            escaped = false
          elsif char == '\\'
            escaped = true
          elsif char == '"'
            break
          else
            io << char
          end
        end
      end
    end
  end

  # `type/subtype; charset=...; boundary=...; name=...`.
  class ContentType < ParameterizedValue
    def self.parse(text : String) : self
      base = ParameterizedValue.parse(text)
      value = base.value.partition('(').first.rstrip.downcase # less a comment
      value = "application/octet-stream" unless value.includes?('/')
      new(value, base.params)
    end

    def self.text_plain(charset : String = "utf-8") : self
      new("text/plain", {"charset" => charset})
    end

    def media_type : String
      value.split('/', 2).first
    end

    def subtype : String
      value.split('/', 2)[1]? || ""
    end

    def charset : String?
      self["charset"]
    end

    def boundary : String?
      self["boundary"]
    end

    def text? : Bool
      media_type == "text"
    end

    def multipart? : Bool
      media_type == "multipart"
    end
  end
end
