require "./spec_helper"

private SIMPLE = <<-MAIL
  From: taskman <taskman@localhost>
  Subject: Pay rent
  Date: Wed, 23 Sep 2026 16:46:49 +0200
  Message-ID: <1790174809.M884992P94253Q1.host@taskman>
  Keywords: bills, monthly
  X-Taskman-Due: 2026-09-30
  Content-Type: text/plain; charset=utf-8
  Content-Transfer-Encoding: 8bit

  Transfer €1200 to the landlord.
  Second line.

  MAIL

private MULTIPART = <<-MAIL
  Subject: =?UTF-8?B?UMOkeSByZW50?=
  MIME-Version: 1.0
  Content-Type: multipart/mixed; boundary="=_b1"

  This is the preamble, ignored.
  --=_b1
  Content-Type: text/plain; charset=iso-8859-1
  Content-Transfer-Encoding: quoted-printable

  Caf=E9 note with a soft=
   break.
  --=_b1
  Content-Type: application/x-taskman+yaml; name=taskman.yaml
  Content-Disposition: attachment; filename=taskman.yaml

  repeat: monthly
  completions:
  - 2026-08-30
  --=_b1
  Content-Type: application/octet-stream
  Content-Disposition: attachment; filename*=utf-8''r%C3%A9%C3%A7u.bin
  Content-Transfer-Encoding: base64

  AAECA/8=
  --=_b1--
  Epilogue, ignored.

  MAIL

describe Mail::Parser do
  it "reads headers and a plain body" do
    message = Mail.parse(SIMPLE)
    message.subject.should eq "Pay rent"
    message.from.should eq "taskman <taskman@localhost>"
    message.date.should eq Time.utc(2026, 9, 23, 14, 46, 49)
    message.message_id.should eq "<1790174809.M884992P94253Q1.host@taskman>"
    message.headers["Keywords"].should eq "bills, monthly"
    message.headers["x-taskman-due"].should eq "2026-09-30"
    message.multipart?.should be_false
    message.text.should eq "Transfer €1200 to the landlord.\nSecond line.\n"
    message.content_type.charset.should eq "utf-8"
  end

  it "accepts CRLF line endings and folded headers" do
    source = SIMPLE.gsub("\n", "\r\n").sub("Subject: Pay rent", "Subject: Pay\r\n  rent\r\n\tnow")
    message = Mail.parse(source)
    message.subject.should eq "Pay rent now"
    message.text.should eq "Transfer €1200 to the landlord.\r\nSecond line.\r\n"
  end

  it "parses a multipart message with every transfer encoding" do
    message = Mail.parse(MULTIPART)
    message.subject.should eq "Päy rent"
    message.multipart?.should be_true
    parts = message.parts.should_not be_nil
    parts.size.should eq 3

    parts[0].text.should eq "Café note with a soft break."
    parts[0].attachment?.should be_false
    message.text.should eq "Café note with a soft break."
    message.text_part.should be parts[0]

    parts[1].content_type.value.should eq "application/x-taskman+yaml"
    parts[1].filename.should eq "taskman.yaml"
    parts[1].attachment?.should be_true
    parts[1].text.should eq "repeat: monthly\ncompletions:\n- 2026-08-30"

    parts[2].filename.should eq "réçu.bin"
    parts[2].body.should eq Bytes[0, 1, 2, 3, 255]

    message.attachments.map(&.filename).should eq ["taskman.yaml", "réçu.bin"]
    message.leaves.size.should eq 3
  end

  it "reads a multipart whose boundary never appears as a plain leaf" do
    message = Mail.parse("Content-Type: multipart/mixed; boundary=zzz\n\njust text\n")
    message.multipart?.should be_false
    message.text.should eq "just text\n"
  end

  it "tells delimiter lines from content that resembles them" do
    body = "--b \t\r\n\r\none\r\n--bc\r\n--b-\r\n--b--x\r\n\r\n--b\r\n--b\r\n\r\ntwo\r\n--b-- \r\n--b\r\nepilogue"
    Mail::Parser.split_multipart(body, "b").should eq ["\r\none\r\n--bc\r\n--b-\r\n--b--x\r\n", "", "\r\ntwo"]
    Mail::Parser.split_multipart("--b\n\none\n--b--", "b ").should eq ["\none"]
  end

  it "tolerates a missing closing delimiter, a missing body and junk header lines" do
    message = Mail.parse("Content-Type: multipart/mixed; boundary=b\n\n--b\n\nonly part\n")
    message.parts.should_not(be_nil).size.should eq 1
    message.text.should eq "only part"

    Mail.parse("Subject: only headers").subject.should eq "only headers"
    Mail.parse("Subject: only headers\n").text.should eq ""

    message = Mail.parse("From mbox line\nSubject: kept\nno colon here\nBad Name: dropped\n\nbody")
    message.headers.map(&.[0]).should eq ["Subject"]
    message.text.should eq "body"
    Mail.parse("").text.should eq ""
    Mail.parse("\nbody only").text.should eq "body only"
  end

  it "keeps a body with undecodable base64 verbatim" do
    message = Mail.parse("Content-Transfer-Encoding: base64\n\n!!! not base64 !!!\n")
    message.text.should eq "!!! not base64 !!!\n"
  end

  it "reads bytes that are not valid UTF-8" do
    raw = String.new(Bytes[0x63, 0xe9, 0x64]) # "céd" in ISO-8859-1

    message = Mail.parse("Subject: #{raw}\nContent-Type: text/plain; charset=iso-8859-1\n\n#{raw}\n")
    message.subject.should eq "c\uFFFDd"
    message.text.should eq "céd\n"

    message = Mail.parse("Content-Type: multipart/mixed; boundary=b\n\n--b\nContent-Type: text/plain; charset=iso-8859-1\n\n#{raw}\n--b--\n")
    message.text.should eq "céd"

    message = Mail.parse("Content-Transfer-Encoding: base64\n\n#{raw}\n")
    message.body.should eq "#{raw}\n".to_slice
  end

  it "stops descending into absurdly nested multiparts" do
    source = String.build do |io|
      150.times { |level| io << "Content-Type: multipart/mixed; boundary=b" << level << "x\n\n--b" << level << "x\n" }
      io << "\nend\n"
    end
    depth = 0
    part = Mail.parse(source).as(Mail::Part)
    while children = part.parts
      depth += 1
      part = children.first
    end
    depth.should eq Mail::Parser::MAX_DEPTH
    String.new(part.body).should end_with "end"
  end

  it "accepts obsolete whitespace before the colon of a header" do
    message = Mail.parse("Subject : old\nX-Tab\t: tab\n : no name\n\nbody")
    message.subject.should eq "old"
    message.headers["X-Tab"].should eq "tab : no name"
  end

  it "ignores comments in the MIME headers" do
    message = Mail.parse("Content-Type: text/plain (a note); charset=iso-8859-1 (Latin)\nContent-Transfer-Encoding: Base64 (x)\n\n6Q==\n")
    message.content_type.value.should eq "text/plain"
    message.text.should eq "é"
    message.to_s.should contain "Content-Transfer-Encoding: base64\n"
    Mail.parse("Content-Transfer-Encoding: quoted-printable;\n\n=41").text.should eq "A"
  end

  it "decodes concatenated base64 chunks" do
    Mail.parse("Content-Transfer-Encoding: base64\n\nYQ==\nYmM=\nZGVm\n").text.should eq "abcdef"
    raw = String.new(Bytes[0x59, 0x51, 0x3d, 0xe9])
    Mail.parse("Content-Transfer-Encoding: base64\n\n#{raw}").body.should eq raw.to_slice
  end

  it "reads encoded words in parameters, whatever they hold" do
    filename = ->(param : String) { Mail.parse("Content-Disposition: attachment; filename=#{param}; size=1\n\n").filename }
    filename.call(%q("=?utf-8?Q?a=22;_=C3=A9.pdf?=")).should eq %q(a"; é.pdf)
    filename.call("=?utf-8?Q?a=3Bb.pdf?=").should eq "a;b.pdf"
    filename.call(%q("=?utf-8?Q?a?= =?utf-8?Q?b?=")).should eq "ab"
    # As written by version 0.3.0 with ascii_headers.
    Mail.parse("Content-Disposition: attachment; =?UTF-8?B?ZmlsZW5hbWU9IsO8?= b.pdf\"\n\n").filename.should eq "ü b.pdf"

    message = Mail.parse("Content-Type: multipart/mïxed; boundary=b\n\n--b\n\nx\n--b--\n")
    copy = Mail.parse(String.build { |io| message.write(io, ascii_headers: true) })
    copy.parts.should_not(be_nil).size.should eq 1
  end

  it "defaults the content type to text/plain in us-ascii" do
    part = Mail.parse("Subject: x\n\nhi")
    part.content_type.value.should eq "text/plain"
    part.content_type.charset.should eq "us-ascii"
    part.text?.should be_true
    Mail.parse("Content-Type:\n\nhi").text_part.should_not be_nil
  end
end

describe Mail::Writer do
  it "writes a text message with 8bit UTF-8 and folds long headers" do
    message = Mail::Message.new
    message.subject = "Päy rent " + "word " * 20
    message.date = Time.utc(2026, 9, 23, 14, 46, 49)
    message.text = "Line one\nLine two"
    output = message.to_s

    output.should start_with("Subject: Päy rent word word")
    output.should contain("\nMIME-Version: 1.0\nContent-Type: text/plain; charset=utf-8\n")
    output.each_line(&.size.should(be <= 78))
    output.should contain("Date: Wed, 23 Sep 2026 14:46:49 +0000\n")
    output.should contain("Content-Type: text/plain; charset=utf-8\nContent-Transfer-Encoding: 7bit\n\nLine one\nLine two\n")

    copy = Mail.parse(output)
    copy.subject.should eq message.subject
    copy.text.should eq "Line one\nLine two\n"
  end

  it "uses 7bit for ASCII text, CRLF when asked, and encoded words for ascii_headers" do
    message = Mail::Message.new
    message.subject = "Päy"
    message.text = "plain\n"
    io = IO::Memory.new
    message.write(io, eol: "\r\n", ascii_headers: true)
    output = io.to_s
    output.should contain("Subject: =?UTF-8?B?UMOkeQ==?=\r\n")
    output.should contain("Content-Transfer-Encoding: 7bit\r\n\r\nplain\r\n")
    Mail.parse(output).subject.should eq "Päy"
  end

  it "round-trips attachments as base64 bytes and keeps declared encodings" do
    message = Mail::Message.new
    message.subject = "With files"
    message.text = "See attached.\n"
    binary = Bytes.new(300) { |index| (index % 256).to_u8 }
    message.attach("data.bin", binary)
    message.attach("notes.txt", "a note\n", "text/plain; charset=utf-8")
    qp = Mail::Part.new
    qp.headers["Content-Type"] = "text/plain; charset=utf-8"
    qp.headers["Content-Transfer-Encoding"] = "quoted-printable"
    qp.body = "Café = good\n".to_slice
    message.add_part(qp)

    output = message.to_s
    output.should contain("Content-Type: multipart/mixed; boundary=")
    output.lines.select(&.starts_with?("Content-Transfer-Encoding")).should eq [
      "Content-Transfer-Encoding: 7bit",
      "Content-Transfer-Encoding: base64",
      "Content-Transfer-Encoding: 7bit",
      "Content-Transfer-Encoding: quoted-printable",
    ]
    output.should contain("Caf=C3=A9 =3D good\n")
    output.each_line(&.size.should(be <= 78))

    copy = Mail.parse(output)
    copy.text.should eq "See attached.\n"
    copy.attachments.map(&.filename).should eq ["data.bin", "notes.txt"]
    copy.attachments[0].body.should eq binary
    copy.attachments[0].content_type.value.should eq "application/octet-stream"
    copy.attachments[1].text.should eq "a note\n"
    copy.parts.should_not(be_nil)[3].text.should eq "Café = good\n"
  end

  it "base64-encodes text that is not clean, and keeps an empty body empty" do
    part = Mail::Part.new
    part.headers["Content-Type"] = "text/plain"
    part.body = "has\0nul".to_slice
    Mail::Writer.choose_encoding(part, nil).should eq "base64"
    part.body = ("x" * 999 + "\n").to_slice
    Mail::Writer.choose_encoding(part, nil).should eq "base64"
    part.body = ("x" * 998 + "\r\n").to_slice
    Mail::Writer.choose_encoding(part, nil).should eq "7bit"
    part.body = "bare\rcr".to_slice
    Mail::Writer.choose_encoding(part, nil).should eq "base64"
    part.body = Bytes.empty
    Mail::Writer.choose_encoding(part, nil).should eq "7bit"
    part.to_s.should eq "MIME-Version: 1.0\nContent-Type: text/plain\nContent-Transfer-Encoding: 7bit\n\n"
  end

  it "gives parts without a usable multipart type a clean one" do
    part = Mail::Part.new(parts: [Mail::Part.new])
    part.to_s.should match(/^Content-Type: multipart\/mixed; boundary="=_[0-9a-f]{24}"$/m)
    part.headers["Content-Type"] = %q(multipart/related; boundary="")
    part.to_s.should match(/^Content-Type: multipart\/related; boundary="=_[0-9a-f]{24}"$/m)
  end

  it "does not corrupt binary data declared quoted-printable" do
    message = Mail.parse("Content-Type: image/png\nContent-Transfer-Encoding: quoted-printable\n\n=89PNG=0D=0A=1A=0A=00=01")
    body = Bytes[0x89, 0x50, 0x4e, 0x47, 13, 10, 26, 10, 0, 1]
    message.body.should eq body
    Mail.parse(message.to_s).body.should eq body

    text = Mail::Part.new(body: ("é" * 999).to_slice)
    Mail::Writer.choose_encoding(text, "Quoted-Printable").should eq "quoted-printable"
  end

  it "normalizes the line breaks of text and wraps base64 at 76 columns" do
    part = Mail::Part.new(body: "\r\na\r\n\nb".to_slice)
    part.to_s.should end_with "7bit\n\n\na\n\nb\n"
    String.build { |io| part.write(io, eol: "\r\n") }.should end_with "7bit\r\n\r\n\r\na\r\n\r\nb\r\n"

    {57, 58, 114}.each do |size|
      part = Mail::Part.new(body: Bytes.new(size))
      lines = part.to_s.split("\n\n", 2)[1].lines
      lines.map(&.size).should eq({57 => [76], 58 => [76, 4], 114 => [76, 76]}[size])
      Base64.decode(lines.join).should eq part.body
    end
  end

  it "labels a multipart 8bit only when a part inside is" do
    message = Mail::Message.new
    message.text = "plain"
    message.attach("a.bin", Bytes[0, 255])
    message.to_s.should_not contain "8bit"
    inner = Mail::Part.new
    inner.text = "é"
    inner.make_multipart!
    message.add_part(inner)
    message.to_s.scan("Content-Transfer-Encoding: 8bit").size.should eq 3
    Mail.parse(message.to_s).leaves.last.text.should eq "é"
  end

  it "does not encode an embedded message" do
    part = Mail::Part.new
    part.content_type = "message/rfc822"
    part.body = "Subject: a\n\nb\n".to_slice
    Mail::Writer.choose_encoding(part, "base64").should eq "7bit"
    Mail::Writer.choose_encoding(part, "quoted-printable").should eq "7bit"
  end

  it "adds no line break to the content of a part" do
    message = Mail::Message.new
    contents = ["abc", "abc\n", "a\n\n", "", "\n", "é"]
    contents.each { |content| message.attach("a.bin", content) }
    message.attach("qp", "x = 1").headers["Content-Transfer-Encoding"] = "quoted-printable"
    {"\n", "\r\n"}.each do |eol|
      copy = Mail.parse(String.build { |io| message.write(io, eol: eol) })
      copy.attachments.map { |part| String.new(part.body).gsub("\r\n", "\n") }.should eq contents + ["x = 1"]
    end
  end

  it "replaces a boundary that the content holds or that is not allowed" do
    source = "Content-Type: multipart/mixed; boundary=b\n\n--b\n\nx\n--b--\n"
    message = Mail.parse(source)
    message.to_s.should contain "boundary=b\n"

    message.attach("copy.eml", source, "message/rfc822")
    copy = Mail.parse(message.to_s)
    copy.leaves.size.should eq 2
    copy.attachments[0].text.should eq source

    message = Mail.parse(source)
    message.add_part(Mail.parse(source))
    Mail.parse(message.to_s).parts.should_not(be_nil).map(&.multipart?).should eq [false, true]

    message.content_type = "multipart/mixed; boundary=\"é\""
    message.to_s.should match(/boundary="=_[0-9a-f]{24}"/)
  end

  it "does not mutate the message while writing" do
    message = Mail::Message.new
    message.text = "x"
    message.attach("a.txt", "a", "text/plain")
    before = message.headers.map { |name, value| {name, value} }
    message.to_s
    message.headers.map { |name, value| {name, value} }.should eq before
    message.headers.has?("MIME-Version").should be_false
  end
end

describe Mail::Part do
  it "promotes a leaf to multipart, moving its content headers into the first part" do
    message = Mail::Message.new
    message.subject = "S"
    message.text = "body"
    message.make_multipart!
    parts = message.parts.should_not be_nil
    parts.size.should eq 1
    parts[0].text.should eq "body"
    parts[0].content_type.value.should eq "text/plain"
    message.content_type.multipart?.should be_true
    message.content_type.boundary.should_not be_nil
    # The boundary holds tspecials, so it must be written as a quoted string.
    message.headers["Content-Type"].should match(/\Amultipart\/mixed; boundary="=_[0-9a-f]{24}"\z/)
    message.headers["Subject"].should eq "S"
    message.body.should be_empty
  end

  it "moves every Content-* header into the first part" do
    message = Mail.parse("Content-Description: note\nSubject: S\ncontent-language: en\n\nbody")
    message.make_multipart!
    message.parts.should_not(be_nil)[0].headers.map(&.[0]).should eq ["Content-Description", "content-language"]
    message.headers.map(&.[0]).should eq ["Subject", "Content-Type"]
  end

  it "declares the charset of attached non-ASCII text" do
    message = Mail::Message.new
    message.attach("a.txt", "é", "text/plain").content_type.charset.should eq "utf-8"
    message.attach("a.txt", "e", "text/plain").content_type.charset.should be_nil
    message.attach("a.txt", "é", "text/plain; charset=UTF-8").content_type.charset.should eq "UTF-8"
    message.attach("a.txt", "é".to_slice, "text/plain").content_type.charset.should be_nil
  end

  it "makes an empty multipart from an empty leaf and accepts parts" do
    message = Mail::Message.new
    message.make_multipart!("alternative")
    message.parts.should_not(be_nil).should be_empty
    message.content_type.value.should eq "multipart/alternative"
    message.add_part(Mail::Part.new).should be_a(Mail::Part)
    message.parts.should_not(be_nil).size.should eq 1
  end

  it "keeps a non-plain text type on text= and forces utf-8" do
    part = Mail::Part.new
    part.headers["Content-Type"] = "text/html; charset=latin1"
    part.text = "<p>hi</p>"
    part.content_type.to_s.should eq "text/html; charset=utf-8"
    part.headers["Content-Type"] = "image/png"
    part.text = "oops"
    part.content_type.value.should eq "text/plain"
  end
end

describe Mail::Message do
  it "brackets ids and splits references" do
    message = Mail::Message.new
    message.message_id = "a@b"
    message.message_id.should eq "<a@b>"
    message.in_reply_to = "<c@d>"
    message.in_reply_to.should eq "<c@d>"
    message.references = ["x@y", "<z@w>"]
    message.headers["References"].should eq "<x@y> <z@w>"
    message.references.should eq ["<x@y>", "<z@w>"]
    message.references = [] of String
    message.headers.has?("References").should be_false
    message.date = nil
    message.headers.has?("Date").should be_false
  end

  it "splits references that are not separated by whitespace" do
    Mail.parse("References: <a@b><c@d>, <e@f>\n g@h\n\n").references.should eq ["<a@b>", "<c@d>", "<e@f>", "g@h"]
  end

  it "generates message ids" do
    id = Mail.message_id("example.org")
    id.should match(/\A<\d+\.[0-9a-f]{16}@example\.org>\z/)
    Mail.message_id.should_not eq Mail.message_id
  end
end
