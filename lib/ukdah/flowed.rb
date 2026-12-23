# frozen_string_literal: true

module Ukdah
  # Joins the lines that a sender broke only to fit 78 columns (RFC 3676).
  module Flowed
    SIGNATURE = "-- "

    module_function

    def unwrap(text, delsp: false)
      paragraphs = []
      open = false
      text.to_s.split(/\r?\n/, -1).each do |line|
        depth = line[/\A>*/].length
        content = line[depth..].delete_prefix(" ")
        # A break inside a paragraph never changes the quote depth.
        open &&= paragraphs.last[0] == depth && content != SIGNATURE
        open ? paragraphs.last[1] << content : paragraphs << [depth, +content]
        open = content.end_with?(" ") && content != SIGNATURE
        paragraphs.last[1].chop! if open && delsp
      end
      paragraphs.map do |depth, content|
        content = content.rstrip unless content == SIGNATURE
        depth.zero? || content.empty? ? "#{">" * depth}#{content}" : "#{">" * depth} #{content}"
      end.join("\n")
    end
  end
end
