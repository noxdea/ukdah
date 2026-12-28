# frozen_string_literal: true

RSpec.describe Ukdah do
  it "has a version number" do
    expect(Ukdah::VERSION).not_to be nil
  end

  it "parses folded and encoded headers" do
    message = described_class::Message.parse(
      "Subject: =?UTF-8?B?5pel5pys?=\n" \
      " X\nFrom: =?UTF-8?B?44GT44KT44Gr44Gh44Gv?= <a@example.test>\n\nbody"
    )
    expect(message.subject).to eq("日本 X")
    expect(message.from.first.name).to eq("こんにちは")
  end

  it "builds tolerant multipart trees and decodes attachments" do
    message = described_class::Message.parse(File.binread(File.join(__dir__, "fixtures", "multipart.eml")))
    expect(message.text_part).not_to be nil
    expect(message.html_part).not_to be nil
    expect(message.decoded(message.text_part)).to include("hello")
    expect(message.attachments.first.filename).to eq("テスト.txt")
    expect(message.attachments.first.body).to eq("abc")
    expect(message.inline_parts["image@example.test"]).not_to be nil
    expect(message.decoded(message.text_part, decoder: ->(bytes, charset) {
      "#{charset}:#{bytes}"
    })).to include("UTF-8:hello")
  end

  it "reads Japanese and malformed messages without raising" do
    japanese = described_class::Message.parse(File.binread(File.join(__dir__, "fixtures", "japanese.eml")))
    broken = described_class::Message.parse(File.binread(File.join(__dir__, "fixtures", "broken.eml")))
    expect(japanese.subject).to eq("日本語")
    expect(japanese.decoded(japanese.text_part)).to include("日本語")
    expect(broken.diagnostics).not_to be_empty
  end

  it "splits mbox envelopes without splitting a body From line" do
    messages = described_class::Mbox.each(File.open(File.join(__dir__, "fixtures", "messages.mbox"), "rb")).to_a
    expect(messages.map(&:subject)).to eq(["one", "two"])
    expect(messages.first.decoded(messages.first.text_part)).to include("From this is body")
  end

  it "groups quote segments and threads replies" do
    expect(Ukdah::Quote.segments("one\n> two\n> three\nfour")).to eq(
      [[0, ["one"]], [1, ["> two", "> three"]], [0, ["four"]]]
    )
    first = described_class::Message.parse("Message-ID: <a@example.test>\n\nfirst")
    reply = described_class::Message.parse("Message-ID: <b@example.test>\nIn-Reply-To: <a@example.test>\n\nreply")
    roots = Ukdah::Thread_.build([first, reply])
    expect(roots.length).to eq(1)
    expect(roots.first.children.map(&:message)).to eq([reply])
  end

  def addresses(value)
    described_class::Address.parse_list(value).map(&:to_a)
  end

  it "reads quoted names, comments, and groups in address lists" do
    expect(addresses('"Doe, \\"J\\"" <a@b.test>, <"c,d"@e.test>'))
      .to eq([['Doe, "J"', "a@b.test", nil], ["", '"c,d"@e.test', nil]])
    expect(addresses('G: a@b.test, "x; y" <c@d.test>;, e@f.test'))
      .to eq([[nil, "a@b.test", "G"], ["x; y", "c@d.test", "G"], [nil, "e@f.test", nil]])
    expect(addresses("undisclosed-recipients:;")).to eq([])
    expect(addresses("a@b.test (x, y), c (z) <c@d.test>")).to eq([["x, y", "a@b.test", nil], ["c", "c@d.test", nil]])
    [nil, "", " , (only a comment)"].each { |value| expect(addresses(value)).to eq([]) }
  end

  it "reads escaped parentheses in a comment" do
    expect(addresses('jane@x.test (Jane \\(J\\) Doe), a@b.test'))
      .to eq([["Jane (J) Doe", "jane@x.test", nil], [nil, "a@b.test", nil]])
    expect(addresses('Jane (a \\) b) <jane@x.test>')).to eq([["Jane", "jane@x.test", nil]])
  end

  it "reads every recipient header and the media type" do
    message = described_class::Message.parse(
      "To: a@b.test\nTo: c@d.test\nCc: e@f.test\nBcc: g@h.test\nReply-To: i@j.test\nContent-Type: Text/HTML\n\nx"
    )
    part = message.parts.first

    expect([message.to, message.cc, message.bcc, message.reply_to].map { |list| list.map(&:email) })
      .to eq([%w[a@b.test c@d.test], %w[e@f.test], %w[g@h.test], %w[i@j.test]])
    expect([part.media_type, part.subtype, part.leaf?]).to eq(["text", "html", true])
  end

  it "reads quoted, split, and encoded parameters" do
    read = lambda do |value|
      diagnostics = []
      [*described_class::Header.content_type(value, diagnostics), diagnostics]
    end

    expect(read.call('text/plain; name="a;b\\"c"; junk; charset=utf-8'))
      .to eq(["text/plain", { "name" => 'a;b"c', "charset" => "utf-8" }, ["malformed parameter ignored: junk"]])
    expect(read.call("x/y; t*1*=%20b; t*0*=iso-8859-1'en'%A3a; t*2=\"c%20\"")).to eq(["x/y", { "t" => "\u00a3a bc%20" }, []])
    expect(read.call("x/y; t*0=a; t*2=b")).to eq(["x/y", { "t" => "ab" }, ["missing RFC 2231 parameter segment: t*1"]])
    expect(read.call("x/y; t*=%41b")).to eq(["x/y", { "t" => "Ab" }, ["malformed RFC 2231 parameter"]])
  end

  it "reads message IDs with and without angle brackets" do
    ids = ->(value) { described_class::Message.parse("References: #{value}\n\n").references }

    expect(ids.call("<a@b> (x) <c@d>")).to eq(%w[a@b c@d])
    expect(ids.call("a@b, c@d")).to eq(%w[a@b c@d])
  end

  it "reads a file without envelopes as one message" do
    expect(described_class::Mbox.each("Subject: x\n\ny").map(&:subject)).to eq(["x"])
    expect(described_class::Mbox.each("").to_a).to eq([])
  end

  it "tells attachments from inline parts" do
    source = "Content-Type: multipart/mixed; boundary=b\n\n" + [
      "Content-Type: text/plain; name=named.txt", "Content-Disposition: attachment", "Content-Disposition: inline",
      "Content-ID: <A@x>", "Content-ID: <b@x>\nContent-Disposition: inline", "Content-ID: <c@x>\nContent-Disposition: attachment"
    ].each_with_index.map { |headers, index| "--b\n#{headers}\n\n#{index}\n" }.join + "--b--\n"
    message = described_class::Message.parse(source)

    expect(message.raw).to eq(source)
    expect(message.diagnostics).to eq([])
    expect(message.attachments.map(&:body)).to eq(%w[0 1 5])
    expect(message.inline_parts.transform_values(&:body)).to eq("a@x" => "3", "<a@x>" => "3", "b@x" => "4", "<b@x>" => "4")
  end

  it "reports what it had to repair" do
    diagnostics = ->(source) { described_class::Message.parse(source).diagnostics }

    expect(diagnostics.call(" x\nA: b\n\n")).to include("header continuation without a header")
    expect(diagnostics.call("A: b\nhello")).to eq(["no empty line between header and body"])
    expect(diagnostics.call("Content-Type: multipart/mixed\n\nx")).to eq(["multipart has no boundary"])
    expect(diagnostics.call("Content-Type: multipart/mixed; boundary=b\n\nx")).to eq(["multipart boundary not found"])
  end

  it "keeps empty lines at the end of quoted and flowed text" do
    expect(described_class::Quote.segments("a\n\n")).to eq([[0, ["a", "", ""]]])
    expect(described_class::Flowed.unwrap("a \nb\n\n")).to eq("a b\n\n")
  end

  it "moves a reply below a missing message to the parent that it names itself" do
    messages = ["Message-ID: <b@x>\nReferences: <r@x>", "Message-ID: <c@x>\nReferences: <missing@x> <b@x>", "Message-ID: <r@x>"]
               .map { |headers| described_class::Message.parse("#{headers}\n\n") }
    roots = described_class::Thread_.build(messages)
    outline = ->(node) { [node.id, node.placeholder?, node.children.map(&outline)] }

    expect(roots.map(&outline)).to eq([["r@x", false, [["b@x", false, [["c@x", false, []]]]]]])
  end

  it "keeps the characters of a quoted name and reads an unpaired quote as text" do
    expect(addresses('"CORP\\\\jane (IT)" <a@b.test>, "6\\" pipe, long" <c@d.test>'))
      .to eq([["CORP\\jane (IT)", "a@b.test", nil], ['6" pipe, long', "c@d.test", nil]])
    expect(addresses('"" <a@b.test>, 6" <c@d.test>')).to eq([["", "a@b.test", nil], ['6"', "c@d.test", nil]])
    expect(addresses('" <a@b.test>').map(&:first)).to eq(['"'])
    expect(addresses("<@a.test,@b.test:j@x.test>, k@x.test").map { |address| address[1] }).to eq(["@a.test,@b.test:j@x.test", "k@x.test"])
  end

  it "decodes an address name after finding the address" do
    expect(addresses("=?UTF-8?Q?A=3Cb=3E?= <j@x.test>, k@x.test (=?UTF-8?B?5pel5pys?=)"))
      .to eq([["A<b>", "j@x.test", nil], ["日本", "k@x.test", nil]])
  end

  it "reads unusual parameters" do
    {
      ";charset=x" => ["", { "charset" => "x" }],
      'x/y; name="C:\\\\x"' => ["x/y", { "name" => "C:\\x" }],
      'x/y; name=6"' => ["x/y", { "name" => '6"' }],
      'x/y; name=""' => ["x/y", { "name" => "" }],
      'x/y; name="' => ["x/y", { "name" => '"' }],
      "x/y; t*0*=utf-8''a; t*1*=b'c'd" => ["x/y", { "t" => "ab'c'd" }],
      "x/y; t*=iso-8859-1''%E9" => ["x/y", { "t" => "\u00e9" }]
    }.each { |value, expected| expect(described_class::Header.content_type(value)).to eq(expected), value }
  end

  it "shortens a malformed header in the diagnostics" do
    diagnostics = []
    described_class::Header.parse("ab#{"c" * 100}", diagnostics)
    expect(diagnostics).to eq(["malformed header ignored: ab#{"c" * 78}"])
  end

  it "decodes a missing part and calls a decoder that takes only bytes" do
    message = described_class::Message.parse("Subject: a\n\nx")
    expect(message.decoded(message.html_part)).to eq("")
    expect(message.decoded(message.text_part, decoder: ->(bytes) { bytes * 2 })).to eq("xx")
  end

  it "reads parts with an odd or missing type" do
    part = ->(headers) { described_class::Message.parse("#{headers}\n\nx").parts.first }
    expect([part.call("Content-Type: text").content_type, part.call("Subject: a").disposition]).to eq(["text/plain", nil])
    expect(part.call("Content-Type: application/a/b").subtype).to eq("a/b")
    inner = part.call("Content-Type: multipart/mixed; boundary=b\n\n--b\nContent-Type: multipart/mixed\n\n\n--b--")
    expect([inner.content_type, inner.leaf?]).to eq(["multipart/mixed", false])
  end

  it "reads 64 levels of parts" do
    nested = ->(levels) { described_class::Message.parse("#{(1..levels).map { |i| "Content-Type: multipart/mixed; boundary=b#{i}\n\n--b#{i}\n" }.join}\nx") }
    expect(nested.call(64).text).to eq("x")
    expect(nested.call(64).diagnostics).not_to include("multipart nested too deeply")
    expect(nested.call(65).diagnostics).to include("multipart nested too deeply")
  end

  describe "Mbox with a Content-Length" do
    let(:envelope) { "From a@example.test Mon Jan  1 00:00:00 2024\n" }

    def bodies(data)
      described_class::Mbox.each(data).map { |message| message.parts.first.body }
    end

    it "takes the body as it is when the length is right" do
      counted = ->(body, length = body.bytesize) { "#{envelope}Content-Length: #{length}\n\n#{body}" }
      expect(bodies(counted.call(">From x\n") * 2)).to eq([">From x\n"] * 2)
      expect(bodies(counted.call("x\r\n\r\n", 1) + envelope + "\ny")).to eq(%w[x y])
      expect(bodies(counted.call("ab\n\n", 1) + envelope + "\ny")).to eq(["ab\n\n", "y"])
      expect(bodies(counted.call("x\n", 9999))).to eq(["x\n"])
    end

    it "finds the end of a message that is longer than what was read" do
      body = "#{envelope}#{"text\n" * 300_000}"
      data = "#{envelope}Content-Length: #{body.bytesize}\n\n#{body}\n#{envelope}\ny"
      expect(bodies(StringIO.new(data))).to eq([body, "y"])
    end
  end

  it "finds envelopes at the edges of what was read" do
    envelope = "From a@example.test Mon Jan  1 00:00:00 2024\n"
    subjects = ->(data) { described_class::Mbox.each(data).map(&:subject) }
    [6, 35].each do |cut|
      first = "#{envelope}Subject: a\n\n"
      data = "#{first}#{"x" * ((1 << 20) - first.bytesize - cut - 1)}\n#{envelope}Subject: b\n\ny"
      expect(subjects.call(StringIO.new(data))).to eq(%w[a b])
    end
    expect(subjects.call("#{envelope}Subject: a\n#{envelope}Subject: b\n\n#{envelope.chomp}")).to eq(["a", "b", nil])
    message = described_class::Mbox.each("#{envelope}Subject: a\n\nx").first
    expect([message.raw, message.diagnostics]).to eq(["Subject: a\n\nx", []])
  end

  it "moves a message with replies to the parent that it names" do
    message = lambda do |id, references = ""|
      described_class::Message.parse("#{"Message-ID: <#{id}>\n" if id}References: #{references}\n\n")
    end
    outline = ->(node) { [node.id, *node.children.map(&outline)] }
    build = ->(*messages) { described_class::Thread_.build(messages).map(&outline) }

    expect(build.call(message.call("d", "<o> <p> <q> <c>"), message.call("e", "<r>"), message.call("c", "<r>"), message.call("r")))
      .to eq([["r", ["e"], ["c", ["d"]]]])
    expect(build.call(message.call("d", "<r> <c>"), message.call("e", "<r>"), message.call("c", "<r>"), message.call("r")))
      .to eq([["r", ["c", ["d"]], ["e"]]])
    expect(build.call(message.call(nil), message.call(nil), message.call("a"), message.call("a")).length).to eq(3)
  end
end
