# frozen_string_literal: true

require_relative "ukdah/version"
require_relative "ukdah/header"
require_relative "ukdah/address"
require_relative "ukdah/part"
require_relative "ukdah/flowed"
require_relative "ukdah/message"
require_relative "ukdah/mbox"
require_relative "ukdah/quote"
require_relative "ukdah/thread"

module Ukdah
  class Error < StandardError; end

  # Labels that Ruby does not know, or that mail clients decode as a superset of the
  # named charset. See https://encoding.spec.whatwg.org/#names-and-labels.
  CHARSETS = {
    "us-ascii" => "UTF-8", "ascii" => "UTF-8", "latin1" => "Windows-1252",
    "iso-8859-1" => "Windows-1252", "iso-8859-9" => "Windows-1254", "tis-620" => "Windows-874",
    "iso-2022-jp" => "CP50221", "shift_jis" => "Windows-31J", "shift-jis" => "Windows-31J",
    "sjis" => "Windows-31J", "x-sjis" => "Windows-31J", "euc-jp" => "CP51932", "x-euc-jp" => "CP51932",
    "euc-kr" => "CP949", "ks_c_5601-1987" => "CP949", "gb2312" => "GB18030", "gbk" => "GB18030"
  }.freeze

  class << self
    def decode_bytes(bytes, charset = nil)
      value = bytes.to_s.b
      value.force_encoding(find_encoding(charset)).encode("UTF-8", invalid: :replace, undef: :replace).scrub
    rescue Encoding::ConverterNotFoundError
      value.force_encoding(Encoding::UTF_8).scrub
    end

    private

    def find_encoding(charset)
      label = charset.to_s[/[\w.:-]+/].to_s.downcase
      return Encoding::UTF_8 if ["", "locale", "external", "filesystem", "internal"].include?(label)

      Encoding.find(CHARSETS.fetch(label, label))
    rescue ArgumentError
      Encoding::UTF_8
    end
  end
end
