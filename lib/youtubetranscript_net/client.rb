# frozen_string_literal: true

module YouTubeTranscriptNet
  DEFAULT_BASE_URL = "https://api.youtubetranscript.net"

  class Client
    attr_reader :transcripts, :batches, :account, :base_url

    # api_key      defaults to ENV["YTT_API_KEY"]; raises Error(API_KEY_REQUIRED) when neither is set
    # base_url     defaults to ENV["YTT_BASE_URL"], then https://api.youtubetranscript.net
    # timeout      seconds for one HTTP request (default 60)
    # max_retries  automatic retries for retryable failures (default 2)
    # transport    optional object responding to call(method, url, headers, body, timeout)
    # sleeper      optional callable taking seconds (tests inject a fake)
    def initialize(api_key: nil, base_url: nil, timeout: 60, max_retries: 2, transport: nil, sleeper: nil)
      key = present(api_key) || present(ENV.fetch("YTT_API_KEY", nil))
      raise Error.new("No API key. Pass api_key: or set YTT_API_KEY.", code: "API_KEY_REQUIRED") unless key

      @base_url = (present(base_url) || present(ENV.fetch("YTT_BASE_URL", nil)) || DEFAULT_BASE_URL).sub(%r{/+\z}, "")
      requester = Requester.new(api_key: key, base_url: @base_url, timeout: timeout, max_retries: max_retries,
                                transport: transport || NetHTTPTransport.new,
                                sleeper: sleeper || ->(seconds) { Kernel.sleep(seconds) if seconds.positive? })
      @transcripts = Transcripts.new(requester)
      @batches = Batches.new(requester)
      @account = Account.new(requester)
    end

    def inspect
      "#<#{self.class.name} base_url=#{@base_url.inspect}>"
    end

    private

    def present(value)
      value.nil? || value.to_s.strip.empty? ? nil : value.to_s.strip
    end
  end
end
