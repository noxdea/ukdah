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
end
