#!/usr/bin/env ruby
# frozen_string_literal: true

require "container_updaters/runner"

service = ARGV.shift
unless service
  warn "Usage: ruby script/container_updaters/update.rb <degoog|fourget|searxng|yacy> [--dry-run]"
  exit 64
end

dry_run = ARGV.delete("--dry-run")
if ARGV.any?
  warn "Unknown arguments: #{ARGV.join(' ')}"
  exit 64
end

begin
  ContainerUpdaters::Runner.new(service).run(dry_run: !dry_run.nil?)
rescue StandardError
  exit 1
end
