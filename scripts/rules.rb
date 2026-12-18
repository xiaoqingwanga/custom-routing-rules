# frozen_string_literal: true

require "yaml"
require "json"
require "ipaddr"
require "fileutils"

# A rule is a [match type, value] pair. Keep exact hosts distinct from suffixes.
class RuleBook
  ROOT = File.expand_path("..", __dir__)
  ALIASES = {"direct" => "custom-direct", "reject" => "custom-reject",
             "scheduled" => "scheduled-block", "web" => "custom-proxy", "bulk" => "heavy-proxy"}.freeze
  TYPES = {"domain" => "domain", "suffix" => "domain_suffix", "cidr" => "ip_cidr"}.freeze
  REQUIRED = %w[geo-uk geo-de geo-us geo-hk geo-sg geo-jp apple-location
                wfc-uk wfc-de wfc-us wfc-hk].freeze
  attr_reader :sets, :warnings

  def initialize(root = ROOT)
    @root = root
    @sets = {}
    @warnings = []
    @domains = []
    @nets = []
    Dir.glob(File.join(root, "rules", "**", "*.yaml")).sort.each { |f| read(f) }
    missing = (REQUIRED + ALIASES.keys) - @sets.keys
    raise "Missing rule sources: #{missing.join(', ')}" unless missing.empty?
    ALIASES.each { |name, old| @sets[old] = @sets.fetch(name) }
    # The old geo paths remain complete for clients that have not migrated.
    @sets.keys.grep(/\Ageo-[a-z]{2}\z/).each do |geo|
      sites = @sets.fetch(geo)
      wfc = geo.sub("geo-", "wfc-")
      @sets["#{geo}-sites"] = sites
      @sets[geo] = sites + @sets.fetch("#{geo}-priority", []) + @sets.fetch(wfc, [])
      @sets["#{geo}-ip"] = @sets.fetch("#{wfc}-ip") if @sets.key?(wfc)
    end
  end

  def check_keys(node)
    if node.mapping?
      keys = node.children.each_slice(2).map { |k, _| k.value }
      raise "Duplicate YAML key" if keys.uniq != keys
    end
    Array(node.children).each { |child| check_keys(child) }
  end

  def read(path)
    part = path.delete_prefix(File.join(@root, "rules") + "/")
    family, file = part.split("/", 2)
    name = File.basename(file.to_s, ".yaml")
    raise "Invalid source path" unless file == "#{name}.yaml" && name.match?(/\A[a-z]+(?:-[a-z]+)*\z/)
    text = File.read(path)
    tree = YAML.parse_stream(text)
    raise "Expected one document" unless tree.children.size == 1
    check_keys(tree)
    data = YAML.safe_load(text)
    raise "Expected a mapping" unless data.is_a?(Hash)
    case family
    when "policy", "service"
      allowed = family == "policy" ? ALIASES.keys : ["apple-location"]
      raise "Unknown policy or service" unless allowed.include?(name)
      add(name, domains(data, name))
    when "geo"
      raise "Invalid region" unless name.size == 2
      priority = data.delete("priority_suffix")
      add("geo-#{name}", domains(data, name))
      add("geo-#{name}-priority", domains({"suffix" => priority}, name)) unless priority.nil?
    when "wfc"
      ops = data.fetch("operators")
      raise "Invalid operators" unless name.size == 2 && data.size == 1 && ops.is_a?(Array)
      names = []
      hosts = []
      ips = []
      ops.each do |op|
        label = op.delete("name")
        raise "Invalid operator" unless label.is_a?(String) && !label.strip.empty? && !names.include?(label)
        names << label
        addresses = op.fetch("cidr", [])
        op.delete("cidr")
        raise "Invalid operator data" unless addresses.is_a?(Array) && (!addresses.empty? || !op.empty?)
        addresses.each { |cidr| ips << network(cidr, name) }
        hosts.concat(domains(op, name))
      end
      add("wfc-#{name}", hosts)
      add("wfc-#{name}-ip", ips)
    else
      raise "Unknown source family"
    end
  rescue StandardError => e
    raise "#{part}: #{e.message}"
  end

  def add(key, rows)
    raise "Duplicate output: #{key}" if @sets.key?(key)
    raise "Empty set: #{key}" if rows.empty? && key != "scheduled"
    @sets[key] = rows.sort
  end

  def domains(mapping, owner)
    mapping.flat_map do |kind, values|
      raise "Unknown domain field #{kind}" unless %w[domain suffix].include?(kind) && values.is_a?(Array)
      values.map do |host|
        valid = host.is_a?(String) && host.bytesize <= 253 &&
          host.split(".", -1).all? { |label| label.match?(/\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\z/) } &&
          host.match?(/[a-z]/) && (host.include?(".") || (owner == "jp" && %w[jp nico].include?(host)))
        raise "Invalid domain: #{host}" unless valid
        @domains.each do |other, type, value|
          raise "Duplicate domain: #{host}" if host == value
          next unless (type == "suffix" && host.end_with?(".#{value}")) ||
                      (kind == "suffix" && value.end_with?(".#{host}"))
          overlap(owner, other, host, value)
        end
        @domains << [owner, kind, host]
        [kind, host]
      end
    end
  end

  def network(cidr, owner)
    net = IPAddr.new(cidr)
    raise "Non-canonical CIDR: #{cidr}" unless cidr == "#{net}/#{net.prefix}"
    @nets.each do |other, existing, value|
      raise "Duplicate CIDR: #{cidr}" if cidr == value
      next unless net.family == existing.family
      overlap(owner, other, cidr, value) if net.include?(existing) || existing.include?(net)
    end
    @nets << [owner, net, cidr]
    ["cidr", cidr]
  end

  def overlap(owner, other, a, b)
    raise "Conflicting policies: #{owner} #{a}, #{other} #{b}" unless owner == other
    @warnings << "Covered pattern in #{owner}: #{a}, #{b}"
  end

  # Keep existing encodings for clients using the original URLs.
  def domain_variant?(key)
    key.match?(/\A(?:geo-[a-z]{2}-(?:sites|priority)|wfc-[a-z]{2}|apple-location)\z/)
  end

  def clash_yaml(rows, simple)
    payload = rows.map do |kind, value|
      if simple
        raise "Non-domain rule in domain provider" unless %w[domain suffix].include?(kind)
        JSON.generate(kind == "suffix" ? "+.#{value}" : value)
      elsif kind == "cidr"
        "#{value.include?(':') ? 'IP-CIDR6' : 'IP-CIDR'},#{value},no-resolve"
      else
        "#{kind == 'suffix' ? 'DOMAIN-SUFFIX' : 'DOMAIN'},#{value}"
      end
    end
    yaml = "# Generated by scripts/build.rb from rules/\n"
    yaml += payload.empty? ? "payload: []\n" : "payload:\n" + payload.map { |v| "  - #{v}\n" }.join
    yaml
  end

  def render(key, rows)
    yaml = clash_yaml(rows, ALIASES.key?(key) || ALIASES.value?(key))
    rule = {}
    rows.each { |kind, v| (rule[TYPES.fetch(kind)] ||= []) << v }
    json = JSON.pretty_generate("version" => 3, "rules" => rule.empty? ? [] : [rule]) + "\n"
    outputs = {"clash/#{key}.yaml" => yaml, "sing-box/#{key}.json" => json}
    outputs["clash/#{key}-domain.yaml"] = clash_yaml(rows, true) if domain_variant?(key)
    outputs
  end

  def files
    @sets.each_with_object({}) { |(key, rows), out| out.merge!(render(key, rows)) }
  end

  def build
    files.each do |path, content|
      full = File.join(@root, path)
      FileUtils.mkdir_p(File.dirname(full))
      File.write(full, content) unless File.file?(full) && File.read(full) == content
    end
  end

  # Independently decode both target grammars before comparing generated bytes.
  def validate
    expected = files
    actual = Dir.glob(File.join(@root, "{clash,sing-box}", "**", "*")).select { |p| File.file?(p) }
    extra = actual.map { |p| p.delete_prefix(@root + "/") } - expected.keys
    raise "Stale outputs: #{extra.join(', ')}" unless extra.empty?
    @sets.each do |key, rows|
      clash = YAML.safe_load(File.read(File.join(@root, "clash/#{key}.yaml"))).fetch("payload").map do |line|
        case line
        when /\ADOMAIN-SUFFIX,(.+)\z/, /\A\+\.(.+)\z/ then ["suffix", $1]
        when /\ADOMAIN,(.+)\z/ then ["domain", $1]
        when /\AIP-CIDR6?,([^,]+),no-resolve\z/ then ["cidr", $1]
        else ["domain", line]
        end
      end
      if domain_variant?(key)
        payload = YAML.safe_load(File.read(File.join(@root, "clash/#{key}-domain.yaml"))).fetch("payload")
        domain = payload.map do |host|
          host.start_with?("+.") ? ["suffix", host.delete_prefix("+.")] : ["domain", host]
        end
        raise "Domain provider semantics differ: #{key}" unless domain.sort == rows.sort
      end
      box = JSON.parse(File.read(File.join(@root, "sing-box/#{key}.json"))).fetch("rules").flat_map do |r|
        r.flat_map { |type, values| values.map { |v| [TYPES.invert.fetch(type), v] } }
      end
      raise "Match semantics differ: #{key}" unless clash.sort == rows.sort && box.sort == rows.sort
    end
    expected.each { |path, text| raise "Rebuild #{path}" unless File.read(File.join(@root, path)) == text }
  end
end
