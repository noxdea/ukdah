# frozen_string_literal: true

module Ukdah
  module Thread_
    class Node
      attr_accessor :parent
      attr_reader :message, :children

      def initialize(message = nil)
        @message = message
        @children = []
        @parent = nil
      end

      def id
        message && message.message_id
      end

      def placeholder?
        message.nil?
      end
    end

    module_function

    def build(messages)
      nodes = {}
      present = Array(messages).filter_map do |message|
        id = normalize(message.message_id).to_s
        next Node.new(message) if id.empty?
        next if nodes.key?(id)

        nodes[id] = Node.new(message)
      end

      placeholders = []
      present.each do |node|
        chain = reference_ids(node.message).map do |id|
          nodes[id] ||= Node.new.tap { |placeholder| placeholders << placeholder }
        end
        chain.each_cons(2) { |parent, child| link(parent, child) if child.parent.nil? }
        link(chain.last, node) if chain.any?
      end
      placeholders.each { |node| prune(node) }

      (present + placeholders).select { |node| node.parent.nil? && !(node.placeholder? && node.children.empty?) }
    end

    # In-Reply-To matters only without References, which name the whole ancestry.
    def reference_ids(message)
      references = Array(message.references)
      references = Array(message.in_reply_to) if references.empty?
      references.map { |id| normalize(id).to_s }.reject(&:empty?).uniq - [normalize(message.message_id)]
    end

    def link(parent, child)
      return if parent.equal?(child) || child.parent.equal?(parent) || ancestor?(child, parent)

      detach(child)
      child.parent = parent
      parent.children << child
    end

    def ancestor?(node, descendant)
      return false if node.children.empty?

      descendant = descendant.parent until descendant.nil? || descendant.equal?(node)
      !descendant.nil?
    end

    def prune(node)
      while node&.placeholder? && node.children.empty?
        parent = node.parent
        detach(node)
        node = parent
      end
    end

    def normalize(id)
      id.to_s.strip.gsub(/\A<|>\z/, "").downcase unless id.nil?
    end

    def detach(node)
      return unless node.parent

      node.parent.children.delete(node)
      node.parent = nil
    end
  end
end
