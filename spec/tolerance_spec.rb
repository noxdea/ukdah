# frozen_string_literal: true

RSpec.describe "Real-world mail" do
  def parse(raw)
    Ukdah::Message.parse(raw)
  end

  def multipart(body, type: "multipart/mixed; boundary=b")
    parse("Content-Type: #{type}\r\n\r\n#{body}")
  end

  def filename(parameter)
    multipart("--b\r\nContent-Type: application/x\r\nContent-Disposition: attachment; #{parameter}\r\n\r\nx\r\n--b--")
      .attachments.first.filename
  end

  describe "headers" do
    it "joins a character split across encoded words" do
      expect(parse("Subject: =?UTF-8?B?5pel5g==?= =?UTF-8?B?nKw=?=\n\n").subject).to eq("日本")
    end

    it "reads raw UTF-8 beside encoded words" do
      expect(parse("Subject: 日本 =?UTF-8?Q?=E3=81=82?=\n\n").subject).to eq("日本 あ")
    end

    it "accepts a language tag and an unknown charset" do
      expect(parse("Subject: =?iso-8859-1*en?Q?na=EFve?=\n\n").subject).to eq("naïve")
      expect(parse("Subject: =?nope?Q?x?=\n\n").subject.encoding).to eq(Encoding::UTF_8)
    end

    it "splits addresses before decoding their names" do
      from = parse("From: =?UTF-8?Q?Doe=2C_John?= <j@example.test>, k@example.test (Kay)\n\n").from
      expect(from.map { |address| [address.name, address.email] })
        .to eq([["Doe, John", "j@example.test"], ["Kay", "k@example.test"]])
    end

    it "does not invent a date" do
      expect(parse("Date: 10:00\n\n").date).to be_nil
      expect(parse("Date: Tue, 2 Jan 2024 12:00:00 +0900 (JST)\n\n").date).to eq(Time.utc(2024, 1, 2, 3))
    end
  end

  describe "charsets" do
    it "decodes as mail clients do" do
      { nil => ["日本", "日本"], "utf-7" => ["x", "x"], "internal" => ["x", "x"],
        "iso-8859-1" => ["\x93q\x94", "“q”"], "iso-2022-jp" => ["\e$B-!\e(B", "①"] }.each do |charset, (bytes, text)|
        message = parse("Content-Type: text/plain#{"; charset=#{charset}" if charset}\n\n".b + bytes.b)
        expect(message.decoded(message.text_part)).to eq(text), charset.inspect
      end
    end
  end

  describe "parameters" do
    it "decodes the file name forms that senders use" do
      expect(filename('filename="=?UTF-8?B?5pel5pys?=.txt"')).to eq("日本.txt")
      expect(filename('filename="日本.txt"')).to eq("日本.txt")
      expect(filename("filename*=UTF-8''%E6%97%A5; filename=x")).to eq("日")
    end

    it "reads a charset after a missing semicolon" do
      message = parse("Content-Type: text/plain charset=iso-8859-1\n\n\xE9".b)
      expect(message.decoded(message.text_part)).to eq("é")
    end
  end

  describe "bodies" do
    it "keeps a part that has no headers" do
      message = multipart("--b\r\n\r\nfirst\r\n--b--")
      expect(message.text_part.body).to eq("first")
      expect(message.diagnostics).to be_empty
    end

    it "keeps line endings in binary parts" do
      expect(multipart("--b\r\nContent-Type: application/x\r\n\r\na\r\nb\n\r\n--b--").parts.first.body).to eq("a\r\nb\n")
    end

    it "does not use a text attachment as the message text" do
      message = multipart("--b\r\nContent-Type: text/plain\r\nContent-Disposition: attachment\r\n\r\nfile\r\n" \
                          "--b\r\nContent-Type: text/plain\r\n\r\ntext\r\n--b--")
      expect(message.text_part.body).to eq("text")
    end

    it "recovers parts from a missing or wrong boundary" do
      ["multipart/mixed", "multipart/mixed; boundary=other"].each do |type|
        message = multipart("--b\r\n\r\nx\r\n--b--", type: type)
        expect(message.text_part.body).to eq("x")
        expect(message.diagnostics).to include("multipart boundary guessed")
      end
    end

    it "decodes quoted-printable soft breaks and joined base64 chunks" do
      message = parse("Content-Transfer-Encoding: quoted-printable\n\na= \nb=\r\nc=3D=ZZ")
      expect(message.parts.first.body).to eq("abc==ZZ")
      expect(Ukdah::Header.decode_base64("YQ==\nYWJj")).to eq("aabc")
    end

    it "bounds multipart nesting" do
      message = parse((1..500).map { |i| "Content-Type: multipart/mixed; boundary=b#{i}\n\n--b#{i}\n" }.join)
      expect(message.diagnostics).to include("multipart nested too deeply")
    end

    it "joins flowed lines, but not across quotes or before a signature" do
      body = "One \r\nparagraph.\r\n\r\n>> Quoted \r\n>> twice \r\n> once\r\n> \r\n From here \r\n-- \r\nAda \r\n"
      text = ->(type) { Ukdah::Message.parse("Content-Type: text/plain; #{type}\r\n\r\n#{body}").text }

      expect(text.("format=Flowed")).to eq("One paragraph.\n\n>> Quoted twice\n> once\n>\nFrom here\n-- \nAda")
      expect(text.("format=flowed; delsp=yes")).to start_with("Oneparagraph.\n\n>> Quotedtwice\n")
      expect(text.("format=fixed")).to eq(body)
      expect(Ukdah::Message.parse("Content-Type: text/html\r\n\r\n<p>").text).to be_nil
    end

    it "opens a forwarded message" do
      part = multipart("--b\r\nContent-Type: message/rfc822\r\n\r\nSubject: inner\r\n\r\nhi\r\n--b--").parts.first
      expect(part.message.subject).to eq("inner")
      expect(parse("Subject: x\n\ny").parts.first.message).to be_nil
    end
  end

  describe Ukdah::Mbox do
    let(:envelope) { "From a@example.test Mon Jan  1 00:00:00 2024\n" }

    it "unescapes From lines" do
      message = described_class.each("#{envelope}Subject: a\n\n>From me\n>>From you\n").first
      expect(message.parts.first.body).to eq("From me\n>From you\n")
    end

    it "ignores a stale Content-Length" do
      data = "#{envelope}Subject: a\nContent-Length: 12\n\nx\n\n#{envelope}Subject: b\n\ny\n"
      messages = described_class.each(data).to_a
      expect(messages.map(&:subject)).to eq(%w[a b])
      expect(messages.first.parts.first.body).to eq("x\n\n")
    end

    it "reads a large mailbox piece by piece" do
      counted = "Subject: c\nContent-Length: #{envelope.bytesize + 2}\n\n#{envelope}z\n\n"
      data = Array.new(40) { |index| "#{envelope}Subject: #{index}\n\n#{"text\n" * 20_000}\n#{envelope}#{counted}" }.join
      io = StringIO.new(data)
      messages = described_class.each(io)

      expect(messages.next.subject).to eq("0")
      expect(io.pos).to be < data.bytesize / 2
      expect(described_class.each(StringIO.new(data)).map(&:subject)).to eq((0...40).flat_map { |index| [index.to_s, "c"] })
      expect(described_class.each(StringIO.new(data)).map { |message| message.parts.first.body }).to eq(described_class.each(data).map { |message| message.parts.first.body })
    end
  end

  describe "structure" do
    it "reads the parts of a digest as messages" do
      message = multipart("--b\n\nSubject: one\n\nfirst\n--b\nContent-Type: text/plain\n\nplain\n--b--", type: "multipart/digest; boundary=b")
      expect(message.leaves.map(&:content_type)).to eq(%w[message/rfc822 text/plain])
      expect(message.leaves.first.message.subject).to eq("one")
    end

    it "keeps the text of a multipart message without parts" do
      ["multipart/mixed", "multipart/mixed; boundary=b"].each do |type|
        expect(multipart("Hi there\n-- \nAda\n", type: type).text).to eq("Hi there\n-- \nAda\n")
      end
    end

    it "finds the body without an empty line before it" do
      expect(parse("Subject: a\n folded\nhello\nworld")).to have_attributes(subject: "a folded", text: "hello\nworld")
      expect(parse("hello there\n\nworld").text).to eq("hello there\n\nworld")
      expect(multipart("--b\nContent-Type: text/html\n<p>x</p>\n\n<p>y</p>\n--b--").html_part.body).to eq("<p>x</p>\n\n<p>y</p>")
      expect(parse("Subject: a\njunk line\nTo: b@example.com\n\nx")).to have_attributes(subject: "a", text: "x")
    end

    it "reads the empty address of a bounce" do
      expect(parse("From: MAILER-DAEMON <>\n\nx").from.first).to have_attributes(name: "MAILER-DAEMON", email: "")
      expect(parse("From: <>\n\nx").from).to eq([])
    end
  end

  describe Ukdah::Thread_ do
    def message(id, references = nil)
      parse("#{"Message-ID: <#{id}>\n" if id}#{"References: #{references}\n" if references}\nx")
    end

    it "keeps messages without an ID and messages that refer to each other" do
      messages = [message(nil), message("a", "<b>"), message("b", "<a>")]
      found = []
      walk = ->(node) { found << node.message; node.children.each(&walk) }
      described_class.build(messages).each(&walk)
      expect(found.compact).to match_array(messages)
    end

    it "links the whole reference chain" do
      roots = described_class.build([message("c", "<a> <b>"), message("d", "<a> <e>")])
      expect(roots.length).to eq(1)
      expect(roots.first.children.length).to eq(2)
    end
  end
end
