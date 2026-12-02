# frozen_string_literal: true

module YouTubeTranscriptNet
  # The only error type the SDK raises.
  #
  #   status       HTTP status (0 for errors raised locally)
  #   code         server `error.code`, or HTTP_<status>, NETWORK_ERROR, TIMEOUT,
  #                API_KEY_REQUIRED, INVALID_REQUEST, TRANSCRIPT_FAILED
  #   request_id   response header X-Request-Id
  #   retry_after  seconds from Retry-After, or nil
  #   details      the server's `error` object as-is (availableLanguages, creditsRequired, ...)
  #   job_id       set on TIMEOUT / failed jobs when a job was involved
  class Error < StandardError
    attr_reader :status, :code, :request_id, :retry_after, :details, :job_id

    def initialize(message, code:, status: 0, request_id: nil, retry_after: nil, details: nil, job_id: nil)
      super(message)
      @status = status
      @code = code
      @request_id = request_id
      @retry_after = retry_after
      @details = details
      @job_id = job_id
    end

    # True for 429, 5xx and NETWORK_ERROR.
    def retryable?
      @status == 429 || (@status >= 500 && @status <= 599) || @code == "NETWORK_ERROR"
    end
    alias retryable retryable?
  end
end
