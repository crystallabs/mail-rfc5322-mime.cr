module Mail
  # The header section: an ordered list of fields whose names compare
  # case-insensitively. Values are kept as single unfolded lines; folding
  # happens on write.
  class Headers
    include Enumerable({String, String})

    record Field, name : String, value : String

    MAX_LINE = 78

    getter fields : Array(Field)

    def initialize
      @fields = [] of Field
    end

    def each(& : {String, String} ->) : Nil
      @fields.each { |field| yield({field.name, field.value}) }
    end

    # The first value of the field, or `nil`.
    def []?(name : String) : String?
      @fields.find { |field| same_name?(field.name, name) }.try(&.value)
    end

    def [](name : String) : String
      self[name]? || raise KeyError.new("Missing header #{name.inspect}")
    end

    def all(name : String) : Array(String)
      @fields.select { |field| same_name?(field.name, name) }.map(&.value)
    end

    def has?(name : String) : Bool
      @fields.any? { |field| same_name?(field.name, name) }
    end

    # Sets the field, replacing every existing one of that name while keeping
    # the first one's position. `nil` deletes.
    def []=(name : String, value : String?) : String?
      if value.nil?
        delete(name)
        return
      end
      field = Field.new(check_name(name), sanitize(value))
      index = @fields.index { |existing| same_name?(existing.name, name) }
      @fields.reject! { |existing| same_name?(existing.name, name) }
      index ? @fields.insert(index, field) : @fields << field
      value
    end

    def add(name : String, value : String) : Nil
      @fields << Field.new(check_name(name), sanitize(value))
    end

    # A field name is one or more printable ASCII characters other than the colon.
    def self.valid_name?(name : String) : Bool
      !name.empty? && name.to_slice.all? { |byte| 33 <= byte <= 126 && byte != ':'.ord }
    end

    def delete(name : String) : Nil
      @fields.reject! { |field| same_name?(field.name, name) }
    end

    def empty? : Bool
      @fields.empty?
    end

    def size : Int32
      @fields.size
    end

    def dup : Headers
      copy = Headers.new
      @fields.each { |field| copy.fields << field }
      copy
    end

    # Writes the section folded at 78 columns; the blank line is the caller's.
    def write(io : IO, eol : String = "\n", ascii_only : Bool = false) : Nil
      @fields.each do |field|
        value = ascii_only ? ascii_value(field) : field.value
        fold(io, "#{field.name}: #{value}", eol)
      end
    end

    def to_s(io : IO) : Nil
      write(io)
    end

    # Encoded words are not allowed in parameters, where RFC 2231 applies.
    private def ascii_value(field : Field) : String
      return field.value if field.value.ascii_only?
      if same_name?(field.name, "Content-Type") || same_name?(field.name, "Content-Disposition")
        value = ParameterizedValue.parse(field.value).to_s
        return value if value.ascii_only?
      end
      EncodedWord.encode_if_needed(field.value)
    end

    # Breaks a header line at spaces so no line exceeds 78 characters when
    # that is possible; a word longer than that is left whole. A run of
    # whitespace is never broken: unfolding would collapse it, and a line of
    # only whitespace is not allowed.
    private def fold(io : IO, line : String, eol : String) : Nil
      if line.size <= MAX_LINE
        io << line << eol
        return
      end

      column = 0
      line.split(/(?<=\S) (?=\S)/).each_with_index do |word, index|
        if index.zero?
          io << word
          column = word.size
        elsif column + 1 + word.size > MAX_LINE
          io << eol << ' ' << word
          column = 1 + word.size
        else
          io << ' ' << word
          column += 1 + word.size
        end
      end
      io << eol
    end

    # A bad name would break the message, or smuggle in another field.
    private def check_name(name : String) : String
      Headers.valid_name?(name) ? name : raise ArgumentError.new("Invalid header name #{name.inspect}")
    end

    private def same_name?(a : String, b : String) : Bool
      a.compare(b, case_insensitive: true) == 0
    end

    # A value must not contain line breaks: a folded one is unfolded, and a
    # stray CR becomes a space too. Invalid UTF-8 is replaced.
    private def sanitize(value : String) : String
      Charset.scrub(value).gsub(/\r?\n[ \t]*|\r/, " ").strip
    end
  end
end
