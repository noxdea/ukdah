# frozen_string_literal: true

module Ukdah
  module Mbox
    ENVELOPE = /^From (?:[^\n]*? )?(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun),? +(?:\d{1,2} +)?(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)\b/

    # The part of a mailbox that is in memory, with the offsets of its envelopes.
    class Window
      CHUNK = 1 << 20

      attr_reader :data, :starts, :eof

      def initialize(source)
        @io = source if source.respond_to?(:read)
        @data = @io ? "".b : source.to_s.b
        @eof = @io.nil?
        @starts = []
        @scanned = 0
        scan
      end

      def fill
        chunk = @io.read(CHUNK)
        chunk ? @data << chunk.b : @eof = true
        scan
      end

      # Whether every envelope up to an offset is known.
      def reaches?(offset) = @eof || @scanned > offset

      # Forgets everything before an offset once that is worth the copy.
      def drop(offset)
        return if offset < CHUNK || @eof

        @data = @data.byteslice(offset, @data.bytesize - offset)
        @starts = @starts.map { |start| start - offset }
        @scanned -= offset
      end

      def line_end(offset)
        newline = @data.index("\n", offset)
        newline ? newline + 1 : @data.bytesize
      end

      private

      # The last line may go on in the next chunk.
      def scan
        limit = @eof ? @data.bytesize : (@data.rindex("\n") || -1) + 1
        while @scanned < limit && (offset = @data.index(ENVELOPE, @scanned)) && offset < limit
          @starts << offset
          @scanned = line_end(offset)
        end
        @scanned = limit
      end
    end
    private_constant :Window

    module_function

    # Reads an IO object as far as each message needs, so a mailbox can be larger than the memory.
    def each(io)
      return enum_for(:each, io) unless block_given?

      window = Window.new(io)
      window.fill until window.starts.any? || window.eof
      if window.starts.empty?
        yield Message.parse(window.data) unless window.data.empty?
        return
      end

      while window.starts.any?
        window.drop(window.starts.first)
        message_start = window.line_end(window.starts.first)
        window.fill until window.starts.length > 1 || window.eof
        next_start = window.starts[1] || window.data.bytesize
        chunk = window.data.byteslice(message_start, next_start - message_start).to_s
        finish = content_length_end(window, chunk, message_start)
        chunk = finish ? window.data.byteslice(message_start, finish - message_start).to_s : chunk.gsub(/^>(?=>*From )/, "")
        window.starts.shift
        window.starts.shift while finish && window.starts.any? && window.starts.first < finish
        window.fill until window.starts.any? || window.eof
        yield Message.parse(chunk)
      end
    end

    # Content-Length is often stale, so it counts only if the message then ends at an
    # envelope or at the end of the file.
    def content_length_end(window, chunk, start)
      header = chunk[/\A.*?\r?\n\r?\n/m]
      length = header && header[/^Content-Length[ \t]*:[ \t]*(\d{1,18})/i, 1]
      return nil unless length

      finish = start + header.bytesize + length.to_i
      window.fill until window.reaches?(finish + 4)
      return nil if finish > window.data.bytesize

      following = window.starts.bsearch { |offset| offset >= finish } || window.data.bytesize
      finish if following - finish <= 4 && window.data.byteslice(finish, following - finish).strip.empty?
    end
  end
end
