module Mail
  # Lenient reading. The header section ends at the first empty line; LF and
  # CRLF both count. A header line without a colon is skipped, folded lines
  # are joined, encoded words are decoded. A multipart whose boundary never
  # appears is read as a plain leaf so no content is lost.
  module Parser
    # Multiparts nested deeper than this are read as plain leaves, so that a
    # hostile message can exhaust neither the stack nor the CPU.
    MAX_DEPTH = 100

    def self.parse(source : String) : Message
      message = Message.new
      fill(message, source)
      message
    end

    # Fills `part` from the raw text of one entity, `depth` levels down.
    def self.fill(part : Part, source : String, depth : Int32 = 0) : Nil
      header_text, body_text = split(source)
      parse_headers(part.headers, header_text)

      type = part.content_type
      boundary = type.boundary
      if type.multipart? && boundary && !boundary.empty? && depth < MAX_DEPTH
        pieces = split_multipart(body_text, boundary)
        unless pieces.empty?
          part.parts = pieces.map do |piece|
            child = Part.new
            fill(child, piece, depth + 1)
            child
          end
          return
        end
      end
      part.body = decode_transfer(body_text, part.headers["Content-Transfer-Encoding"]?)
    end

    # The header section and the body, without the empty line between them.
    def self.split(source : String) : {String, String}
      return {"", source.lchop("\r\n").lchop("\n")} if source.starts_with?("\n") || source.starts_with?("\r\n")
      # Works on bytes: the body may be in any charset, which a regex rejects.
      line = 0
      while newline = source.byte_index('\n'.ord, line)
        if newline == line || (newline == line + 1 && source.byte_at(line) == '\r'.ord)
          return {source.byte_slice(0, line).chomp, source.byte_slice(newline + 1)}
        end
        line = newline + 1
      end
      {source, ""}
    end

    def self.parse_headers(headers : Headers, text : String) : Nil
      name = nil
      value = String::Builder.new
      flush = -> do
        if field = name
          headers.add(field, decode_value(field, value.to_s))
        end
        name = nil
        value = String::Builder.new
      end

      Charset.scrub(text).each_line do |line|
        if (line.starts_with?(' ') || line.starts_with?('\t')) && name
          value << ' ' << line.strip
          next
        end
        flush.call
        field, separator, rest = line.partition(':')
        # RFC 5322 §4.5 lets old messages have whitespace before the colon.
        field = field.rstrip
        next if separator.empty? || !Headers.valid_name?(field)
        name = field
        value << rest.strip
      end
      flush.call
    end

    # Decodes the encoded words of a value. Those in a parameter, though not
    # allowed there, are common; one may hold quotes or semicolons, so the
    # parameters are told apart first.
    private def self.decode_value(name : String, value : String) : String
      return value unless value.includes?("=?")
      if {"content-type", "content-disposition"}.includes?(name.downcase)
        parsed = ParameterizedValue.parse(value)
        # An encoded word outside the parameters, seen as a value or as a
        # nameless parameter, may hold separators itself.
        unless parsed.value.includes?("=?") || parsed.params.has_key?("")
          parsed.params.transform_values! { |param| EncodedWord.decode(param) }
          return parsed.to_s
        end
      end
      EncodedWord.decode(value)
    end

    # The raw text of each part between the boundary lines; the preamble and
    # epilogue are dropped, and a missing closing delimiter is tolerated.
    def self.split_multipart(body : String, boundary : String) : Array(String)
      delimiter = "--#{boundary}".rstrip.to_slice
      bytes = body.to_slice
      pieces = [] of String
      start = nil # of the current part
      line = 0

      while line < bytes.size
        newline = body.byte_index('\n'.ord, line)
        following = newline ? newline + 1 : bytes.size
        if found = delimiter_kind(bytes[line, following - line], delimiter)
          pieces << piece(body, start, line) if start
          start = found.open? ? following : nil
          break if found.close?
        end
        line = following
      end
      pieces << piece(body, start, bytes.size) if start
      pieces
    end

    def self.decode_transfer(text : String, encoding : String?) : Bytes
      case normalize_encoding(encoding)
      when "base64"
        begin
          decode_base64(text.delete(&.ascii_whitespace?))
        rescue Base64::Error
          text.to_slice
        end
      when "quoted-printable"
        QuotedPrintable.decode(text)
      else
        text.to_slice
      end
    end

    # Several encoded chunks may follow each other, each with its own padding.
    private def self.decode_base64(text : String) : Bytes
      padding = text.byte_index('='.ord)
      return Base64.decode(text) unless padding && text.rstrip('=').bytesize > padding

      io = IO::Memory.new
      text.scan(/[^=]+=*/) { |match| io.write(Base64.decode(match[0])) }
      io.to_slice
    rescue ArgumentError
      # Not even valid UTF-8, which the regex rejects.
      raise Base64::Error.new("Invalid base64")
    end

    # The bare lowercase name, without a comment or stray parameters.
    def self.normalize_encoding(encoding : String?) : String?
      encoding.try(&.split(/[;(]/, 2).first.strip.downcase)
    end

    private enum Delimiter
      Open
      Close
    end

    # Which delimiter `line` is, trailing whitespace ignored; `nil` for content.
    private def self.delimiter_kind(line : Bytes, delimiter : Bytes) : Delimiter?
      return unless line.size >= delimiter.size && line[0, delimiter.size] == delimiter
      rest = line[delimiter.size..]
      closing = rest.size >= 2 && rest[0] == '-'.ord && rest[1] == '-'.ord
      rest = rest[2..] if closing
      return unless rest.all?(&.unsafe_chr.ascii_whitespace?)
      closing ? Delimiter::Close : Delimiter::Open
    end

    # The text from `start` to `finish`, less the line break before the
    # boundary, which belongs to the boundary and not to the part.
    private def self.piece(body : String, start : Int32, finish : Int32) : String
      finish -= 1 if finish > start && body.byte_at(finish - 1) == '\n'.ord
      finish -= 1 if finish > start && body.byte_at(finish - 1) == '\r'.ord
      body.byte_slice(start, finish - start)
    end
  end
end
