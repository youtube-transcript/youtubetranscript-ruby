# frozen_string_literal: true

require "json"
require "securerandom"
require "uri"
require "timeout"

module YouTubeTranscriptNet
  # Builds requests, maps failures onto Error, and applies the retry rules.
  # Internal: use Client.
  class Requester
    MAX_RETRY_AFTER = 60

    NETWORK_ERRORS = [
      SocketError, SystemCallError, IOError, EOFError, OpenSSL::SSL::SSLError,
      Net::ProtocolError, Net::HTTPBadResponse
    ].freeze

    attr_reader :sleeper

    def initialize(api_key:, base_url:, timeout:, max_retries:, transport:, sleeper:)
      @api_key = api_key
      @base_url = base_url
      @timeout = timeout
      @max_retries = max_retries
      @transport = transport
      @sleeper = sleeper
    end

    # Sends a request and returns the TransportResponse of a 2xx answer.
    # `retry_ok` says whether the call may be repeated automatically (GET, DELETE and
    # POST /v1/transcript with an Idempotency-Key).
    def execute(method, path, query: nil, body: nil, headers: {}, retry_ok: false)
      url = build_url(path, query)
      payload = body.nil? ? nil : JSON.generate(body)
      all_headers = default_headers(payload).merge(headers)
      attempt = 0
      loop do
        return send_once(method, url, all_headers, payload)
      rescue Error => e
        raise unless retry_ok && e.retryable? && attempt < @max_retries

        @sleeper.call(backoff(e, attempt))
        attempt += 1
      end
    end

    # Same as execute, then parses the JSON body (symbol keys).
    def json(method, path, **opts)
      response = execute(method, path, **opts)
      text = response.body.to_s
      return {} if text.strip.empty?

      JSON.parse(text, symbolize_names: true)
    rescue JSON::ParserError
      raise Error.new("The server answered with invalid JSON.", code: "INVALID_RESPONSE",
                                                                 status: response.status,
                                                                 request_id: response.headers["x-request-id"])
    end

    private

    def build_url(path, query)
      url = "#{@base_url}#{path}"
      pairs = (query || {}).reject { |_, v| v.nil? }.map { |k, v| [k.to_s, v.to_s] }
      pairs.empty? ? url : "#{url}?#{URI.encode_www_form(pairs)}"
    end

    def default_headers(payload)
      headers = {
        "Authorization" => "Bearer #{@api_key}",
        "User-Agent" => "youtubetranscript-net-ruby/#{VERSION}",
        "Accept" => "application/json"
      }
      headers["Content-Type"] = "application/json" if payload
      headers
    end

    def send_once(method, url, headers, payload)
      response = begin
        @transport.call(method, url, headers, payload, @timeout)
      rescue Net::OpenTimeout, Net::ReadTimeout, Net::WriteTimeout, Timeout::Error
        raise Error.new("The request timed out after #{@timeout} seconds.", code: "TIMEOUT")
      rescue *NETWORK_ERRORS => e
        raise Error.new("Network error: #{e.message}", code: "NETWORK_ERROR")
      end
      return response if response.status >= 200 && response.status < 300

      raise error_from(response)
    end

    def error_from(response)
      request_id = response.headers["x-request-id"]
      retry_after = parse_retry_after(response.headers["retry-after"])
      details = nil
      begin
        parsed = JSON.parse(response.body.to_s, symbolize_names: true)
        details = parsed[:error] if parsed.is_a?(Hash) && parsed[:error].is_a?(Hash)
      rescue JSON::ParserError
        details = nil
      end

      if details && details[:code]
        message = details[:message] || "Request failed with HTTP #{response.status}."
        Error.new(message, code: details[:code].to_s, status: response.status, request_id: request_id,
                           retry_after: retry_after, details: details, job_id: details[:jobId])
      else
        Error.new("Request failed with HTTP #{response.status}.", code: "HTTP_#{response.status}",
                                                                  status: response.status, request_id: request_id,
                                                                  retry_after: retry_after)
      end
    end

    def parse_retry_after(value)
      return nil if value.nil?

      seconds = Float(value.to_s.strip, exception: false)
      return nil if seconds.nil? || seconds.negative?

      (seconds % 1).zero? ? seconds.to_i : seconds
    end

    def backoff(error, attempt)
      return [error.retry_after, MAX_RETRY_AFTER].min if error.retry_after

      (0.5 * (2**attempt)) + (rand * 0.25)
    end
  end
end
