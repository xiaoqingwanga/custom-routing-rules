# frozen_string_literal: true
require_relative "rules"
book = RuleBook.new
book.validate
book.warnings.each { |msg| warn "WARN: #{msg}" }
puts "Checked #{book.sets.size} pairs"
