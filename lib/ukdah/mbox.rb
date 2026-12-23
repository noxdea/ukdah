# frozen_string_literal: true

module Ukdah
  module Mbox
    ENVELOPE = /^From (?:[^\n]*? )?(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun),? +(?:\d{1,2} +)?(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)\b/

    module_function

    def each(io)
      return enum_for(:each, io) unless block_given?

      data = (io.respond_to?(:read) ? io.read : io).to_s.b
      starts = envelope_offsets(data)
      if starts.empty?
        yield Message.parse(data) unless data.empty?
        return
      end

      index = 0
      while index < starts.length
        message_start = line_end(data, starts[index])
        next_start = starts[index + 1] || data.bytesize
        chunk = data.byteslice(message_start, next_start - message_start).to_s
        finish = content_length_end(data, chunk, message_start, starts)
        if finish
          yield Message.parse(data.byteslice(message_start, finish - message_start).to_s)
          index += 1 while index < starts.length && starts[index] < finish
        else
          yield Message.parse(chunk.gsub(/^>(?=>*From )/, ""))
          index += 1
        end
      end
    end

    def envelope_offsets(data)
      result = []
      position = 0
      while (offset = data.index(ENVELOPE, position))
        result << offset
        position = line_end(data, offset)
      end
      result
    end

    def line_end(data, offset)
      newline = data.index("\n", offset)
      newline ? newline + 1 : data.bytesize
    end

    # Content-Length is often stale, so it counts only if the message then ends at an
    # envelope or at the end of the file.
    def content_length_end(data, chunk, start, starts)
      header = chunk[/\A.*?\r?\n\r?\n/m]
      length = header && header[/^Content-Length[ \t]*:[ \t]*(\d{1,18})/i, 1]
      return nil unless length

      finish = start + header.bytesize + length.to_i
      return nil if finish > data.bytesize

      following = starts.bsearch { |offset| offset >= finish } || data.bytesize
      finish if following - finish <= 4 && data.byteslice(finish, following - finish).strip.empty?
    end
  end
end
