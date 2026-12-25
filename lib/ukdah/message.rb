# frozen_string_literal: true

require "time"

module Ukdah
  class Message
    attr_reader :headers, :parts, :raw, :diagnostics

    def initialize(headers:, parts:, raw:, diagnostics: [])
      @headers = headers
      @parts = parts
      @raw = raw
      @diagnostics = diagnostics
    end

    def self.parse(bytes)
      Parser.new(bytes).parse
    end

    def header(name)
      headers_all(name).first
    end

    def headers_all(name)
      Array(@headers[name.to_s.downcase]).map { |value| Header.decode(value) }
    end

    def from
      addresses("from")
    end

    def to
      addresses("to")
    end

    def cc
      addresses("cc")
    end

    def bcc
      addresses("bcc")
    end

    def reply_to
      addresses("reply-to")
    end

    def subject
      header("subject")
    end

    def date
      value = header("date")
      # Time.parse fills in the current date for a bare weekday or time.
      return nil unless value && Date._parse(value).key?(:year)

      Time.rfc2822(value)
    rescue ArgumentError
      begin
        Time.parse(value)
      rescue ArgumentError
        nil
      end
    end

    def message_id
      Header.message_ids(header("message-id")).first
    end

    def in_reply_to
      Header.message_ids(header("in-reply-to"))
    end

    def references
      Header.message_ids(header("references"))
    end

    def text_part
      find_part { |part| part.content_type == "text/plain" }
    end

    def html_part
      find_part { |part| part.content_type == "text/html" }
    end

    def attachments
      leaves.select do |part|
        part.disposition == "attachment" || !part.filename.to_s.empty?
      end
    end

    def inline_parts
      leaves.each_with_object({}) do |part, result|
        next if part.content_id.to_s.empty?
        next unless part.disposition == "inline" || part.disposition.to_s.empty?

        id = normalize_content_id(part.content_id)
        result[id] = part
        result["<#{id}>"] = part
      end
    end

    def decoded(part, decoder: nil)
      return "" unless part

      bytes = part.body.to_s.dup.force_encoding(Encoding::BINARY)
      charset = part.parameters["charset"]
      if decoder
        result = decoder.arity == 1 ? decoder.call(bytes) : decoder.call(bytes, charset)
        return result.to_s
      end
      Ukdah.decode_bytes(bytes, charset)
    end

    # The plain-text body for display, with the lines of a format=flowed part joined.
    def text(decoder: nil)
      part = text_part or return
      value = decoded(part, decoder: decoder)
      return value unless part.parameters["format"].to_s.casecmp?("flowed")

      Flowed.unwrap(value, delsp: part.parameters["delsp"].to_s.casecmp?("yes"))
    end

    def leaves
      parts.flat_map { |part| part.each_leaf.to_a }
    end

    private

    def addresses(name)
      Array(@headers[name]).flat_map { |value| Address.parse_list(Ukdah.decode_bytes(value)) }
    end

    def find_part
      leaves.find { |part| part.disposition != "attachment" && yield(part) }
    end

    def normalize_content_id(value)
      value.to_s.strip.gsub(/\A<|>\z/, "").downcase
    end

    class Parser
      MAX_DEPTH = 64
      FIELD_NAME = /[!-9;-~]+[ \t]*:/

      def initialize(bytes)
        @raw = bytes.to_s.dup.force_encoding(Encoding::BINARY)
        @diagnostics = []
      end

      def parse
        headers, body = entity(@raw.sub(/\A(?:\r?\n)+(?=#{FIELD_NAME})/, ""))
        root = part_from(headers, body, 0)
        parts = root.multipart? ? root.parts : [root]
        Message.new(headers: headers, parts: parts, raw: @raw, diagnostics: @diagnostics)
      rescue StandardError => error
        @diagnostics << "parser recovered from #{error.class}: #{error.message}"
        Message.new(headers: {}, parts: [], raw: @raw, diagnostics: @diagnostics)
      end

      private

      def entity(bytes)
        match = bytes.match(/(?:\A|\r?\n)\r?\n/)
        head = match ? bytes.byteslice(0, match.begin(0)) : bytes
        # Lines after the last field are body text that lacks the empty line before it.
        if (stray = stray_body(head))
          @diagnostics << "no empty line between header and body"
          return [Header.parse(head.byteslice(0, stray), @diagnostics), bytes.byteslice(stray..)]
        end

        [Header.parse(head, @diagnostics), match ? bytes.byteslice(match.end(0)..) : ""]
      end

      # The offset of the first line after the last field and its continuations.
      def stray_body(head)
        offset = 0
        head.each_line.inject(nil) do |stray, line|
          start = offset
          offset += line.bytesize
          next if line.match?(/\A#{FIELD_NAME}/o)

          stray || (start unless line.match?(/\A[ \t]/))
        end
      end

      def child_entity(bytes)
        bytes.match?(/\A(?:\r?\n|#{FIELD_NAME})/) ? entity(bytes) : [{}, bytes]
      end

      def part_from(headers, body, depth, default_type = "text/plain")
        type, parameters = Header.content_type(first(headers, "content-type"), @diagnostics)
        type = default_type if !type.include?("/") || first(headers, "content-type").strip.empty?
        disposition, disposition_parameters = Header.disposition(first(headers, "content-disposition"), @diagnostics)
        disposition = nil if disposition.nil? || disposition.empty?
        filename = disposition_parameters["filename"] || parameters["name"]
        filename &&= Header.decode(filename)
        content_id = Header.decode(first(headers, "content-id").to_s).strip
        encoding = first(headers, "content-transfer-encoding")[/[\w-]+/].to_s.downcase

        if type.start_with?("multipart/")
          default_type = type == "multipart/digest" ? "message/rfc822" : "text/plain"
          children = multipart_children(body, parameters["boundary"], depth, default_type)
          type = "text/plain" if children.nil? && !body.strip.empty?
          children ||= []
          return Part.new(content_type: type, parameters: parameters, disposition: disposition,
                          filename: filename, content_id: content_id, encoding: encoding,
                          body: children.empty? ? transfer_decode(body, encoding) : nil, parts: children)
        end

        Part.new(content_type: type, parameters: parameters, disposition: disposition,
                 filename: filename, content_id: content_id, encoding: encoding,
                 body: transfer_decode(body, encoding), parts: [])
      end

      def multipart_children(body, boundary, depth, default_type)
        if depth >= MAX_DEPTH
          @diagnostics << "multipart nested too deeply"
          return []
        end

        sections = split_sections(body, boundary) unless boundary.to_s.empty?
        unless sections
          @diagnostics << (boundary.to_s.empty? ? "multipart has no boundary" : "multipart boundary not found")
          return unless (guess = guess_boundary(body))

          @diagnostics << "multipart boundary guessed"
          sections = split_sections(body, guess)
        end
        sections.reject { |section| section.strip.empty? }.map { |section| part_from(*child_entity(section), depth + 1, default_type) }
      end

      # Slices the body instead of splitting it into lines, so binary parts keep their bytes.
      def split_sections(body, boundary)
        delimiter = Regexp.new("(?:\\A|\\r?\\n)--#{Regexp.escape(boundary.b)}(--)?[ \\t]*(\\r?\\n|\\z)".b, Regexp::NOENCODING)
        sections = []
        start = nil
        position = 0
        found = false
        while (match = delimiter.match(body, position))
          found = true
          sections << body.byteslice(start, match.begin(0) - start) if start && match.begin(0) > start
          start = match[1] ? nil : match.end(0)
          # The line break may also introduce the next delimiter.
          position = match.begin(2)
          break if position >= body.bytesize
        end
        return unless found

        if start
          sections << body.byteslice(start..).to_s
          @diagnostics << "multipart boundary terminator missing"
        end
        sections
      end

      # Finds a first delimiter line that occurs again, for a missing or wrong boundary.
      def guess_boundary(body)
        match = body.match(/^--(\S[^\r\n]{0,199}?)[ \t]*\r?$/) or return
        match[1] if match.post_match.match?(Regexp.new("^--#{Regexp.escape(match[1])}(?:--)?[ \\t]*\\r?$".b, Regexp::NOENCODING))
      end

      def transfer_decode(body, encoding)
        value = body.to_s.dup.force_encoding(Encoding::BINARY)
        case encoding.to_s.downcase
        when "base64"
          Header.decode_base64(value)
        when "quoted-printable"
          value.gsub(/=(?:([0-9A-Fa-f]{2})|[ \t]*(?:\r?\n|\z))/) { Regexp.last_match(1)&.hex&.chr }
        else
          value
        end
      rescue StandardError => error
        @diagnostics << "transfer decoding failed for #{encoding}: #{error.message}"
        value
      end

      def first(headers, name)
        Array(headers[name]).first.to_s
      end
    end
  end
end
