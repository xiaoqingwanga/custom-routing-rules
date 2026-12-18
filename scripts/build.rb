# frozen_string_literal: true
require_relative "rules"
book = RuleBook.new
book.build
book.validate
puts "Generated and checked #{book.sets.size} pairs"
