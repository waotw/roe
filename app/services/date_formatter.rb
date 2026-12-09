class DateFormatter
  DEFAULT_PRESET = "long"

  PRESETS = {
    "long"           => { label: "August 15, 2012", strftime: "%B %d, %Y" },
    "day_month_year" => { label: "15 August 2012",  strftime: "%-d %B %Y" },
    "short_us"       => { label: "Aug 15, 2012",    strftime: "%b %-d, %Y" },
    "short_uk"       => { label: "15 Aug 2012",     strftime: "%-d %b %Y" },
    "iso"            => { label: "2012-08-15",      strftime: "%Y-%m-%d" },
    "numeric_us"     => { label: "08/15/2012",      strftime: "%m/%d/%Y" },
    "numeric_uk"     => { label: "15/08/2012",      strftime: "%d/%m/%Y" },
    "month_year"     => { label: "August 2012",     strftime: "%B %Y" }
  }.freeze

  HUMAN_TOKENS = {
    "YYYY" => "%Y",
    "YY"   => "%y",
    "MMMM" => "%B",
    "MMM"  => "%b",
    "MM"   => "%m",
    "M"    => "%-m",
    "DD"   => "%d",
    "D"    => "%-d"
  }.freeze

  HUMAN_TOKEN_RE = /#{HUMAN_TOKENS.keys.join("|")}/

  def self.select_options
    PRESETS.map { |key, info| [ info[:label], key ] }
  end

  def self.format(value, format = nil)
    date = parse(value)
    return nil unless date

    spec = format.to_s.strip.presence ||
           SiteConfig.content("date_format").to_s.strip.presence ||
           DEFAULT_PRESET

    pattern = if (preset = PRESETS[spec])
      preset[:strftime]
    elsif spec.include?("%")
      spec
    else
      spec.gsub(HUMAN_TOKEN_RE, HUMAN_TOKENS)
    end

    date.strftime(pattern)
  end

  def self.parse(value)
    return nil if value.nil?
    return value if value.respond_to?(:strftime)

    Date.parse(value.to_s)
  rescue ArgumentError
    nil
  end
end
