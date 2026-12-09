require "test_helper"

class DateFormatterTest < ActiveSupport::TestCase
  SAMPLE = Date.new(2012, 8, 15)

  test "formats all named presets" do
    assert_equal "August 15, 2012", DateFormatter.format(SAMPLE, "long")
    assert_equal "15 August 2012",  DateFormatter.format(SAMPLE, "day_month_year")
    assert_equal "Aug 15, 2012",    DateFormatter.format(SAMPLE, "short_us")
    assert_equal "15 Aug 2012",     DateFormatter.format(SAMPLE, "short_uk")
    assert_equal "2012-08-15",      DateFormatter.format(SAMPLE, "iso")
    assert_equal "08/15/2012",      DateFormatter.format(SAMPLE, "numeric_us")
    assert_equal "15/08/2012",      DateFormatter.format(SAMPLE, "numeric_uk")
    assert_equal "August 2012",     DateFormatter.format(SAMPLE, "month_year")
  end

  test "formats human token patterns" do
    assert_equal "31 May 2013",   DateFormatter.format("2013-05-31", "DD MMM YYYY")
    assert_equal "5 Aug 2012",    DateFormatter.format("2012-08-05", "D MMM YYYY")
    assert_equal "05 August 12",  DateFormatter.format("2012-08-05", "DD MMMM YY")
    assert_equal "2012/08/05",    DateFormatter.format("2012-08-05", "YYYY/MM/DD")
  end

  test "formats direct strftime patterns" do
    assert_equal "15 Aug 2012", DateFormatter.format(SAMPLE, "%-d %b %Y")
  end

  test "returns nil for nil or invalid dates" do
    assert_nil DateFormatter.format(nil, "short_uk")
    assert_nil DateFormatter.format("not-a-date", "short_uk")
  end

  test "falls back to SiteConfig.content date_format when no override is given" do
    original = SiteConfig.method(:content)
    SiteConfig.define_singleton_method(:content) { |key| key == "date_format" ? "short_uk" : original.call(key) }

    assert_equal "15 Aug 2012", DateFormatter.format(SAMPLE)
    assert_equal "2012-08-15",  DateFormatter.format(SAMPLE, "iso")
  ensure
    SiteConfig.define_singleton_method(:content, original)
  end
end
