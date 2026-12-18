# frozen_string_literal: true
# Read-only network review. Never add or delete domain rules based on DNS.
require "open3"
require_relative "rules"

def fetch(url, *options)
  body, status = Open3.capture2("curl", "-fsSL", "--max-time", "12", "--retry", "1", *options, url)
  raise "download failed" unless status.success? && !body.empty?
  body
end

def notice(message)
  warn "::warning::#{message.gsub(/[\r\n]/, ' ')}"
end

book = RuleBook.new
book.validate
sets = book.sets
ignored = %w[ads-pixiv.net bluekai.com im-apps.net ladsp.com socdm.com adx.promo
             amebaowndme.com amebame.com amebaownd.com hayabusa.dev hayabusa.io hayabusa.media
             dlsite.com.tw dlsitestudio.com triokini.com]
upstream = []
complete = true
%w[pixiv dmm niconico abema tver dlsite unext].each do |name|
  begin
    body = fetch("https://api.github.com/repos/MetaCubeX/meta-rules-dat/contents/geo/geosite/#{name}.yaml?ref=meta",
                 "-H", "Accept: application/vnd.github.raw+json")
    entries = YAML.safe_load(body).fetch("payload")
    raise "empty" if entries.empty?
    entries.each do |pattern|
      raise "unexpected pattern" unless pattern.match?(/\A(?:\+\.)?[a-z0-9.-]+\z/)
      upstream << [pattern.start_with?("+.") ? "suffix" : "domain", pattern.sub(/\A\+\./, "")]
    end
  rescue StandardError
    complete = false
    notice("Could not compare #{name}. Retry before reviewing removals.")
  end
end
jp = sets.fetch("geo-jp")
upstream.uniq.each do |kind, host|
  covered = jp.any? do |type, name|
    type == "suffix" ? host == name || host.end_with?(".#{name}") : kind == type && host == name
  end
  notice("Review new JP #{kind} #{host}") unless covered || ignored.include?(host)
end
if complete
  (jp - upstream - [%w[suffix jp], %w[suffix syosetu.com]]).each { |r| notice("Review JP local-only #{r.last}") }
end
checked = 0
sets.keys.grep(/\Awfc-[a-z]{2}\z/).each do |name|
  ranges = sets.fetch("#{name}-ip").map { |_, v| IPAddr.new(v) }
  sets.fetch(name).each do |_, host|
    next unless host.include?("epdg") || host == "wo.vzwwo.com"
    checked += 1
    begin
      result = JSON.parse(fetch("https://dns.google/resolve?name=#{host}&type=A"))
      ips = result.fetch("Answer", []).select { |rr| rr["type"] == 1 }.map { |rr| IPAddr.new(rr["data"]) }
      notice("#{name} #{host} no A record, DNS status #{result['Status']}") if ips.empty?
      ips.each { |ip| notice("#{name} #{host} uncovered #{ip}") unless ranges.any? { |net| net.include?(ip) } }
    rescue StandardError
      notice("#{name} DNS lookup incomplete for #{host}")
    end
  end
end
puts "Reviewed #{checked} gateways and #{upstream.uniq.size} JP upstream patterns"
