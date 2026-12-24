module Mail
  # Strict writing. Headers are folded at 78 columns and written as UTF-8 (or
  # as encoded words when asked). Content that is clean text, whatever its
  # media type (no NUL, no bare CR, no line over 998 bytes), goes out 7bit or
  # 8bit with its line breaks normalized to `eol`; anything else goes base64
  # in 76-column lines. A declared base64 or quoted-printable encoding is
  # honoured, except quoted-printable for binary data.
  module Writer
    BASE64_LINE = 76

    # What RFC 2046 §5.1.1 allows.
    BOUNDARY = /\A[0-9A-Za-z'()+_,\-.\/:=? ]{0,69}[0-9A-Za-z'()+_,\-.\/:=?]\z/

    def self.boundary : String
      "=_#{Random::Secure.hex(12)}"
    end

    def self.write(part : Part, io : IO, eol : String = "\n", ascii_headers : Bool = false, top : Bool = true) : Nil
      headers = part.headers.dup
      add_mime_version(headers) if top && !headers.has?("MIME-Version")

      if children = part.parts
        type = part.content_type
        type = ContentType.new("multipart/mixed") unless type.multipart?
        boundary = type.boundary
        boundary = self.boundary unless boundary && BOUNDARY.matches?(boundary) && children.none? { |child| holds?(child, "--#{boundary}") }
        type["boundary"] = boundary
        headers["Content-Type"] = type.to_s
        # RFC 2045 §6.4: a multipart with 8bit content must say so.
        headers["Content-Transfer-Encoding"] = eight_bit?(part) ? "8bit" : nil
        headers.write(io, eol, ascii_headers)
        io << eol
        children.each do |child|
          io << "--" << boundary << eol
          write(child, io, eol, ascii_headers, top: false)
          # The line break before a boundary belongs to the boundary, so the
          # part keeps its own final one, or the lack of it.
          io << eol
        end
        io << "--" << boundary << "--" << eol
      else
        encoding = choose_encoding(part, headers["Content-Transfer-Encoding"]?)
        headers["Content-Transfer-Encoding"] = encoding
        headers.write(io, eol, ascii_headers)
        io << eol
        write_body(part.body, encoding, io, eol, final_eol: top)
      end
    end

    def self.choose_encoding(part : Part, declared : String?) : String
      declared = Parser.normalize_encoding(declared)
      body = part.body
      # RFC 2046 §5.2.1 allows no such encoding for an embedded message.
      declared = nil if declared && part.content_type.value == "message/rfc822" && textual?(body)
      return "base64" if declared == "base64"
      if declared == "quoted-printable"
        # Its line breaks are rewritten to `eol`, which would corrupt binary data.
        return binary?(body) ? "base64" : "quoted-printable"
      end
      return "7bit" if body.empty?
      return "base64" unless textual?(body)
      body.all?(&.< 128) ? "7bit" : "8bit"
    end

    # Whether a line of the part starts with `delimiter`, which would end it
    # early, as when a message is attached to a copy of itself.
    private def self.holds?(part : Part, delimiter : String) : Bool
      if children = part.parts
        return true if part.content_type.boundary.try { |inner| "--#{inner}".starts_with?(delimiter) }
        return children.any? { |child| holds?(child, delimiter) }
      end
      rest = part.body
      bytes = delimiter.to_slice
      while rest.size >= bytes.size
        return true if rest[0, bytes.size] == bytes
        break unless newline = rest.index('\n'.ord.to_u8)
        rest += newline + 1
      end
      false
    end

    # Whether any leaf goes out 8bit.
    private def self.eight_bit?(part : Part) : Bool
      if children = part.parts
        children.any? { |child| eight_bit?(child) }
      else
        choose_encoding(part, part.headers["Content-Transfer-Encoding"]?) == "8bit"
      end
    end

    # Goes in front of the first Content-* header, or last.
    private def self.add_mime_version(headers : Headers) : Nil
      index = headers.fields.index(&.name.downcase.starts_with?("content-")) || headers.size
      headers.fields.insert(index, Headers::Field.new("MIME-Version", "1.0"))
    end

    private def self.write_body(body : Bytes, encoding : String, io : IO, eol : String, final_eol : Bool) : Nil
      case encoding
      when "base64"
        encoded = Base64.strict_encode(body).to_slice
        while encoded.size > 0
          line = encoded[0, {BASE64_LINE, encoded.size}.min]
          io.write(line)
          io << eol
          encoded += line.size
        end
      when "quoted-printable"
        encoded = QuotedPrintable.encode(body, eol)
        io << encoded
        io << eol if final_eol && !encoded.empty? && !encoded.ends_with?(eol)
      else
        while body.size > 0
          unless size = body.index('\n'.ord.to_u8)
            io.write(body)
            io << eol if final_eol
            break
          end
          line = body[0, size]
          line = line[0, size - 1] if size > 0 && line[-1] == '\r'.ord
          io.write(line)
          io << eol
          body += size + 1
        end
      end
    end

    # Holds a NUL byte or a CR that is not part of CRLF.
    private def self.binary?(body : Bytes) : Bool
      body.each_with_index do |byte, index|
        return true if byte == 0 || (byte == 13 && body[index + 1]? != 10)
      end
      false
    end

    # No NUL byte, no CR that is not part of CRLF, no line over 998 bytes
    # (the line break itself not counted).
    private def self.textual?(body : Bytes) : Bool
      run = 0
      body.each_with_index do |byte, index|
        case byte
        when 0
          return false
        when 13
          return false unless index + 1 < body.size && body[index + 1] == 10
        when 10
          run = 0
        else
          run += 1
          return false if run > 998
        end
      end
      true
    end
  end
end
