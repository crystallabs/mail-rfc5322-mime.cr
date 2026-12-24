module Mail
  # RFC 2047 encoded words, `=?charset?B?base64?=` and `=?charset?Q?text?=`,
  # as they appear in Subject and other unstructured headers.
  module EncodedWord
    # Spaces are not allowed in the encoded text, but some writers leave them
    # in the Q encoding.
    WORD    = /=\?[^?\s]+\?(?:[Bb]\?[^?\s]*|[Qq]\?[^?\r\n]*)\?=/
    PATTERN = /=\?([^?\s]+)\?([BbQq])\?([^?\r\n]*)\?=/
    # Whitespace between two adjacent encoded words carries no meaning.
    BETWEEN = /(#{WORD})[ \t\r\n]+(?=#{WORD})/
    # One or more adjacent encoded words.
    RUN = /(?:#{WORD})+/

    MAX_WORD = 75

    # Replaces every encoded word in `text` with its decoded form. Adjacent
    # words in the same charset are decoded together, so a multi-byte
    # character that a careless writer split across two words survives.
    def self.decode(text : String) : String
      return text unless text.includes?("=?")
      Charset.scrub(text).gsub(BETWEEN, "\\1").gsub(RUN) do |run|
        words = run.scan(PATTERN).map do |match|
          {verbatim: match[0], charset: Charset.normalize(match[1]), bytes: decode_text(match[2], match[3])}
        end
        words.chunk_while { |a, b| a[:bytes] && b[:bytes] && a[:charset] == b[:charset] }.join do |group|
          next group.first[:verbatim] unless group.first[:bytes]
          bytes = IO::Memory.new
          group.each { |word| bytes.write(word[:bytes].as(Bytes)) }
          Charset.decode(bytes.to_slice, group.first[:charset])
        end
      end
    end

    # Encodes `text` as a run of UTF-8 B-encoded words, each at most 75
    # characters, split on character boundaries.
    def self.encode(text : String) : String
      prefix = "=?UTF-8?B?"
      # 75 - prefix - "?=", in base64 groups of 4 for 3 bytes.
      max_bytes = ((MAX_WORD - prefix.size - 2) // 4) * 3
      words = [] of String
      chunk = IO::Memory.new
      text.each_char do |char|
        if chunk.bytesize + char.bytesize > max_bytes
          words << prefix + Base64.strict_encode(chunk.to_slice) + "?="
          chunk.clear
        end
        chunk << char
      end
      words << prefix + Base64.strict_encode(chunk.to_slice) + "?=" unless chunk.empty?
      words.join(' ')
    end

    # The bytes of one word's encoded text; `nil` when they do not decode.
    private def self.decode_text(encoding : String, text : String) : Bytes?
      case encoding.upcase
      when "B" then Base64.decode(text)
      else          QuotedPrintable.decode(text, q_encoding: true)
      end
    rescue Base64::Error
      nil
    end

    # `text` if it is plain ASCII. Otherwise each run of space-separated
    # words holding non-ASCII characters is replaced by encoded words, and
    # the ASCII words around it are kept, so that `Käte <k@example.com>`
    # keeps a readable address. Whitespace between adjacent encoded words is
    # dropped on decoding, so a run is encoded as one unit, spaces included.
    # So is a literal word that would itself be taken for an encoded one.
    def self.encode_if_needed(text : String) : String
      return text if text.ascii_only?
      pieces = [] of String
      run = [] of String
      text.split(' ').each do |word|
        if word.ascii_only? && !word.empty? && !word.includes?("=?")
          pieces << encode(run.join(' ')) unless run.empty?
          run.clear
          pieces << word
        else
          run << word
        end
      end
      pieces << encode(run.join(' ')) unless run.empty?
      pieces.join(' ')
    end
  end
end
