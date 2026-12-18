# frozen_string_literal: true
require "minitest/autorun"
require "tmpdir"
require "fileutils"
require_relative "../scripts/rules"

class RulesTest < Minitest::Test
  def setup
    @root = Dir.mktmpdir
    FileUtils.cp_r(File.join(RuleBook::ROOT, "rules"), @root)
  end

  def teardown
    FileUtils.remove_entry_secure(@root)
  end

  def book
    RuleBook.new(@root)
  end

  def rewrite(path, text)
    File.write(File.join(@root, "rules", path + ".yaml"), text)
  end

  def test_stable_generation_and_compatibility
    model = book
    model.build
    model.validate
    assert_equal model.files, book.files
    RuleBook::ALIASES.each { |a, b| assert_equal model.sets[a], model.sets[b] }
    %w[us uk de hk].each do |cc|
      combined = %W[geo-#{cc}-sites geo-#{cc}-priority wfc-#{cc}].flat_map { |k| model.sets.fetch(k, []) }
      assert_equal combined.sort, model.sets.fetch("geo-#{cc}").sort
      assert_equal model.sets["geo-#{cc}-ip"], model.sets["wfc-#{cc}-ip"]
    end
    assert_empty model.sets["scheduled"]
    assert_includes model.sets["wfc-hk-ip"], ["cidr", "180.219.135.18/32"]
  end

  def test_semantics
    sets = book.sets
    %w[appldnld swcdn swdist swdownload oscdn osrecovery download.developer devimages-cdn
       audiocontentdownload sylvan playground-cdn playground-assets-cdn].each do |name|
      assert_includes sets["direct"], ["domain", "#{name}.apple.com"]
    end
    assert_includes sets["geo-jp-sites"], ["domain", "abematv.akamaized.net"]
    assert_includes sets["bulk"], ["suffix", "googlevideo.com"]
    {"hk" => "hk.chinamobile.com", "uk" => "ctexcel.com", "jp" => "nico.ms"}.each do |cc, host|
      rule = ["suffix", host]
      assert_includes sets.fetch("geo-#{cc}-priority"), rule
      refute_includes sets.fetch("geo-#{cc}-sites"), rule
      assert_includes sets.fetch("geo-#{cc}"), rule
    end
  end

  def test_bad_domains_and_conflicts
    ["suffix: [1.2.3.4]", "suffix: [bad..name]", "suffix: [foo.com, foo.com]",
     "domain: [x.com]\ndomain: [y.com]", "domain: [voxi.co.uk]", "suffix: [test.pixiv.net]",
     "cidr: [192.0.2.1/32]", "unknown: [host.test]", "suffix: [.uk]"].each do |value|
      rewrite("policy/web", value)
      assert_raises(RuntimeError) { book }
    end
  end

  def test_networks
    ["192.0.2.17/24", "192.0.2.1", "bad", "88.82.0.0/19", "88.82.1.0/24"].each do |ip|
      rewrite("wfc/hk", "operators:\n  - name: Test\n    suffix: [a.test]\n    cidr: ['#{ip}']\n")
      assert_raises(RuntimeError) { book }
    end
  end

  def test_drift
    model = book
    model.build
    path = File.join(@root, "sing-box/direct.json")
    File.write(path, File.read(path).sub('"domain":', '"domain_suffix":'))
    assert_raises(RuntimeError) { model.validate }
    model.build
    File.open(File.join(@root, "clash/direct.yaml"), "a") { |f| f.puts "# drift" }
    assert_raises(RuntimeError) { model.validate }
    model.build
    File.write(File.join(@root, "clash/stale.yaml"), "payload: []")
    assert_raises(RuntimeError) { model.validate }
  end
end
