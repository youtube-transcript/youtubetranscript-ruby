# frozen_string_literal: true

require "net/http"
require "openssl"
require "uri"

module YouTubeTranscriptNet
  # What a transport returns. `headers` keys are lower-case strings.
  TransportResponse = Struct.new(:status, :headers, :body, keyword_init: true)

  # The default transport, built on Net::HTTP. A transport is any object that responds to
  #
  #   call(method, url, headers, body, timeout) -> TransportResponse
  #
  # and raises Net::OpenTimeout / Net::ReadTimeout / Timeout::Error on timeouts and any
  # SystemCallError / SocketError / IOError / OpenSSL::SSL::SSLError on network failures.
  # Pass your own with `Client.new(transport: ...)`.
  class NetHTTPTransport
    def call(method, url, headers, body, timeout)
      uri = URI.parse(url)
      request = request_class(method).new(uri.request_uri, headers)
      request.body = body if body

      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = uri.scheme == "https"
      http.open_timeout = timeout
      http.read_timeout = timeout
      http.write_timeout = timeout
      http.max_retries = 0 # retries are the SDK's job (see Requester), never Net::HTTP's
      http.start do |conn|
        response = conn.request(request)
        TransportResponse.new(
          status: response.code.to_i,
          headers: response.each_header.to_h { |k, v| [k.downcase, v] },
          body: response.body.to_s
        )
      end
    end

    private

    def request_class(method)
      case method
      when :get then Net::HTTP::Get
      when :post then Net::HTTP::Post
      when :delete then Net::HTTP::Delete
      else raise ArgumentError, "unsupported method #{method.inspect}"
      end
    end
  end
end
