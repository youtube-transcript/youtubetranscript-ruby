# frozen_string_literal: true

require "test_helper"

class ClientTest < Minitest::Test
  include ClientHelper

  Y = YouTubeTranscriptNet

  def with_env(vars)
    old = vars.keys.to_h { |k| [k, ENV.fetch(k, nil)] }
    vars.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
    yield
  ensure
    old.each { |k, v| v.nil? ? ENV.delete(k) : ENV[k] = v }
  end

  def test_missing_api_key_raises_without_a_request
    with_env("YTT_API_KEY" => nil) do
      error = assert_raises(Y::Error) { Y::Client.new }
      assert_equal "API_KEY_REQUIRED", error.code
      assert_equal 0, error.status
    end
    with_env("YTT_API_KEY" => "") do
      assert_equal "API_KEY_REQUIRED", assert_raises(Y::Error) { Y::Client.new }.code
    end
  end

  def test_api_key_and_base_url_fall_back_to_environment
    start_server { |_r, _i| [200, {}, { credits: { available: 3 } }] }
    with_env("YTT_API_KEY" => "ytt_from_env", "YTT_BASE_URL" => "#{@server.url}///") do
      c = Y::Client.new
      assert_equal @server.url, c.base_url
      c.account.usage
      assert_equal "Bearer ytt_from_env", @server.requests.first.headers["authorization"]
    end
  end

  def test_explicit_arguments_beat_environment
    start_server { |_r, _i| [200, {}, {}] }
    with_env("YTT_API_KEY" => "ytt_env", "YTT_BASE_URL" => "http://127.0.0.1:1") do
      Y::Client.new(api_key: "ytt_arg", base_url: @server.url).account.usage
      assert_equal "Bearer ytt_arg", @server.requests.first.headers["authorization"]
    end
  end

  def test_headers_on_get_and_post
    start_server { |r, _i| r.method == "POST" ? [200, {}, SUCCESS_BODY] : [200, {}, { title: "x" }] }
    c = client
    c.transcripts.info("jNQXAC9IVRw")
    get = @server.requests.last
    assert_equal "Bearer ytt_test", get.headers["authorization"]
    assert_equal "youtubetranscript-net-ruby/0.1.1", get.headers["user-agent"]
    assert_equal "application/json", get.headers["accept"]
    refute get.headers.key?("content-type")

    c.transcripts.get("jNQXAC9IVRw")
    post = @server.requests.last
    assert_equal "application/json", post.headers["content-type"]
    assert_match(/\A\h{8}-\h{4}-4\h{3}-[89ab]\h{3}-\h{12}\z/, post.headers["idempotency-key"])
  end

  def test_get_request_body_and_query
    start_server { |_r, _i| [200, {}, SUCCESS_BODY] }
    result = client.transcripts.get("https://youtu.be/jNQXAC9IVRw", language: "en", format: "text",
                                                                   include_timestamp: false, send_metadata: true)
    body = @server.requests.first.json
    assert_equal({ url: "https://youtu.be/jNQXAC9IVRw", waitMs: 10_000, language: "en", format: "text",
                   includeTimestamp: false, sendMetadata: true }, body)
    assert_equal "success", result.status
    assert_equal "Me at the zoo", result.transcript.title
    assert_equal 1.2, result.transcript.segments.first.start
    assert_equal "kept", result.raw[:extra]
    assert_equal 19, result.length_seconds
  end

  def test_submit_sends_once_and_returns_a_job
    start_server { |_r, _i| [202, {}, { status: "pending", jobId: JOB_ID, stage: "queued" }] }
    job = client.transcripts.submit("jNQXAC9IVRw", wait_ms: 0)
    assert_equal 1, @server.requests.size
    assert_equal 0, @server.requests.first.json[:waitMs]
    assert_instance_of Y::Job, job
    assert_equal JOB_ID, job.job_id
    assert_empty sleeps
  end

  def test_query_methods_and_paths
    start_server do |r, _i|
      case r.route
      when "GET /v1/library/transcripts" then [200, {}, { transcripts: [], total: 0, page: 1, pageSize: 5, langs: [] }]
      when %r{download\z} then [200, {}, "WEBVTT\n\nhello é"]
      when "GET /v1/batch/b1/export" then [200, { "Content-Type" => "application/zip" }, "PK\x03\x04".b]
      else [200, {}, { removed: true }]
      end
    end
    c = client
    assert_equal 5, c.transcripts.list(q: "zoo", page_size: 5)[:pageSize]
    assert_equal({ "q" => "zoo", "pageSize" => "5" }, @server.requests.last.query)

    text = c.transcripts.download("jNQXAC9IVRw", "vtt", language: "en")
    assert_equal Encoding::UTF_8, text.encoding
    assert text.start_with?("WEBVTT")
    assert_equal "/v1/library/transcripts/youtube/jNQXAC9IVRw/download?format=vtt&language=en", @server.requests.last.path

    assert_equal({ removed: true }, c.transcripts.delete("jNQXAC9IVRw", language: "en"))
    assert_equal "DELETE", @server.requests.last.method

    bytes = c.batches.export("b1", timestamps: false)
    assert_equal Encoding::BINARY, bytes.encoding
    assert bytes.start_with?("PK")
    assert_equal({ "format" => "zip", "timestamps" => "false" }, @server.requests.last.query)

    assert_equal({ removed: true }, c.batches.delete("b1"))
    assert_equal "/v1/library/batches/b1", @server.requests.last.path
  end

  def test_path_segments_are_escaped
    start_server { |_r, _i| [200, {}, { removed: true }] }
    client.transcripts.delete("a b/c")
    assert_equal "/v1/library/transcripts/youtube/a%20b%2Fc", @server.requests.first.path
  end

  # ---- errors ----

  def test_server_error_is_mapped
    start_server do |_r, _i|
      [404, { "X-Request-Id" => "req_1" },
       { error: { code: "LANGUAGE_NOT_AVAILABLE", message: "No such language", availableLanguages: %w[en de] } }]
    end
    error = assert_raises(Y::Error) { client.transcripts.get("jNQXAC9IVRw", language: "fr") }
    assert_equal "LANGUAGE_NOT_AVAILABLE", error.code
    assert_equal 404, error.status
    assert_equal "No such language", error.message
    assert_equal "req_1", error.request_id
    assert_equal %w[en de], error.details[:availableLanguages]
    refute error.retryable?
    assert_nil error.retry_after
  end

  def test_non_json_error_uses_http_code
    start_server { |_r, _i| [418, {}, "<html>teapot</html>"] }
    error = assert_raises(Y::Error) { client.account.usage }
    assert_equal "HTTP_418", error.code
    assert_equal 418, error.status
    assert_nil error.details
  end

  def test_retryable_flag
    assert Y::Error.new("x", code: "RATE_LIMITED", status: 429).retryable?
    assert Y::Error.new("x", code: "X", status: 503).retryable?
    assert Y::Error.new("x", code: "NETWORK_ERROR").retryable?
    refute Y::Error.new("x", code: "TIMEOUT").retryable?
    refute Y::Error.new("x", code: "INVALID_VIDEO", status: 400).retryable?
  end

  def test_network_error
    server = FakeServer.new { |_r, _i| [200, {}, {}] }
    url = server.url
    server.stop
    c = Y::Client.new(api_key: "ytt_test", base_url: url, max_retries: 0)
    error = assert_raises(Y::Error) { c.account.usage }
    assert_equal "NETWORK_ERROR", error.code
    assert_equal 0, error.status
    assert error.retryable?
  end

  def test_request_timeout_is_not_retried
    start_server { |_r, _i| :hang }
    c = client(timeout: 0.3)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    error = assert_raises(Y::Error) { c.account.usage }
    assert_equal "TIMEOUT", error.code
    assert_equal 0, error.status
    refute error.retryable?
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 2
    assert_equal 1, @server.requests.size
  end

  # ---- retries ----

  def test_get_retries_5xx_with_backoff
    start_server { |_r, i| i < 2 ? [503, {}, { error: { code: "UNAVAILABLE", message: "down" } }] : [200, {}, { ok: 1 }] }
    assert_equal({ ok: 1 }, client.account.usage)
    assert_equal 3, @server.requests.size
    assert_equal 2, sleeps.size
    assert_in_delta 0.5, sleeps[0], 0.26
    assert_in_delta 1.0, sleeps[1], 0.26
  end

  def test_retry_after_is_used_and_capped
    start_server do |_r, i|
      case i
      when 0 then [429, { "Retry-After" => "7" }, { error: { code: "RATE_LIMITED", message: "slow" } }]
      when 1 then [429, { "Retry-After" => "500" }, { error: { code: "RATE_LIMITED", message: "slow" } }]
      else [200, {}, { ok: 1 }]
      end
    end
    client.account.usage
    assert_equal [7, 60], sleeps
  end

  def test_gives_up_after_max_retries
    start_server { |_r, _i| [429, { "Retry-After" => "3" }, { error: { code: "RATE_LIMITED", message: "slow" } }] }
    error = assert_raises(Y::Error) { client(max_retries: 2).account.usage }
    assert_equal 3, @server.requests.size
    assert_equal 429, error.status
    assert_equal 3, error.retry_after
    assert error.retryable?
  end

  def test_zero_max_retries_never_retries
    start_server { |_r, _i| [503, {}, "" ] }
    assert_raises(Y::Error) { client(max_retries: 0).account.usage }
    assert_equal 1, @server.requests.size
  end

  def test_client_errors_are_not_retried
    start_server { |_r, _i| [400, {}, { error: { code: "INVALID_VIDEO", message: "bad" } }] }
    assert_raises(Y::Error) { client.transcripts.info("nope") }
    assert_equal 1, @server.requests.size
  end

  def test_delete_is_retried
    start_server { |_r, i| i.zero? ? [502, {}, ""] : [200, {}, { removed: true }] }
    assert_equal({ removed: true }, client.transcripts.delete("jNQXAC9IVRw"))
    assert_equal 2, @server.requests.size
  end

  def test_transcript_post_is_retried_with_the_same_idempotency_key
    start_server { |_r, i| i < 2 ? [503, {}, ""] : [200, {}, SUCCESS_BODY] }
    result = client.transcripts.get("jNQXAC9IVRw")
    assert_equal "success", result.status
    keys = @server.requests.map { |r| r.headers["idempotency-key"] }
    assert_equal 3, keys.size
    assert_equal 1, keys.uniq.size
    refute_nil keys.first
  end

  def test_each_call_gets_a_new_idempotency_key
    start_server { |_r, _i| [200, {}, SUCCESS_BODY] }
    c = client
    c.transcripts.get("jNQXAC9IVRw")
    c.transcripts.get("jNQXAC9IVRw")
    keys = @server.requests.map { |r| r.headers["idempotency-key"] }
    refute_equal keys[0], keys[1]
  end

  def test_batch_create_is_never_retried
    start_server { |_r, _i| [503, {}, { error: { code: "UNAVAILABLE", message: "down" } }] }
    assert_raises(Y::Error) { client.batches.create(items: ["https://youtu.be/jNQXAC9IVRw"]) }
    assert_equal 1, @server.requests.size
    assert_empty sleeps
  end

  def test_batch_retry_is_never_retried
    start_server { |_r, _i| [429, { "Retry-After" => "1" }, { error: { code: "RATE_LIMITED", message: "slow" } }] }
    assert_raises(Y::Error) { client.batches.retry("b1") }
    assert_equal 1, @server.requests.size
  end

  # ---- transcript polling ----

  def test_get_polls_a_202_job_until_success
    start_server do |r, i|
      if r.method == "POST" then [202, {}, { status: "pending", jobId: JOB_ID, stage: "queued" }]
      elsif i < 3 then [200, {}, { status: "processing", jobId: JOB_ID, stage: "asr" }]
      else [200, {}, SUCCESS_BODY]
      end
    end
    result = client.transcripts.get("jNQXAC9IVRw", poll_interval: 0.01)
    assert_equal "success", result.status
    assert_equal ["POST /v1/transcript", "GET /v1/transcript/job/#{JOB_ID}", "GET /v1/transcript/job/#{JOB_ID}",
                  "GET /v1/transcript/job/#{JOB_ID}"], @server.requests.map(&:route)
    assert_equal [0.01, 0.01, 0.01], sleeps
  end

  def test_get_raises_the_job_error_when_the_job_fails
    start_server do |r, _i|
      if r.method == "POST" then [202, {}, { status: "pending", jobId: JOB_ID }]
      else [200, {}, { status: "failed", jobId: JOB_ID, error: { code: "NO_TRANSCRIPT", message: "Extraction failed." } }]
      end
    end
    error = assert_raises(Y::Error) { client.transcripts.get("jNQXAC9IVRw") }
    assert_equal "NO_TRANSCRIPT", error.code
    assert_equal JOB_ID, error.job_id
  end

  def test_failed_job_without_code_is_transcript_failed
    start_server do |r, _i|
      r.method == "POST" ? [202, {}, { status: "pending", jobId: JOB_ID }] : [200, {}, { status: "failed", jobId: JOB_ID }]
    end
    assert_equal "TRANSCRIPT_FAILED", assert_raises(Y::Error) { client.transcripts.get("jNQXAC9IVRw") }.code
  end

  def test_get_times_out_with_the_job_id
    start_server do |r, _i|
      r.method == "POST" ? [202, {}, { status: "pending", jobId: JOB_ID }] : [200, {}, { status: "processing", jobId: JOB_ID }]
    end
    c = Y::Client.new(api_key: "ytt_test", base_url: @server.url)
    error = assert_raises(Y::Error) { c.transcripts.get("jNQXAC9IVRw", timeout: 0.3, poll_interval: 0.05) }
    assert_equal "TIMEOUT", error.code
    assert_equal JOB_ID, error.job_id
  end

  def test_rate_limit_while_polling_waits_and_continues
    start_server do |r, i|
      if r.method == "POST" then [202, {}, { status: "pending", jobId: JOB_ID }]
      elsif i < 4 then [429, { "Retry-After" => "4" }, { error: { code: "RATE_LIMITED", message: "slow" } }]
      else [200, {}, SUCCESS_BODY]
      end
    end
    # max_retries: 0 so the 429 reaches the polling loop itself.
    result = client(max_retries: 0).transcripts.get("jNQXAC9IVRw", timeout: 600, poll_interval: 2)
    assert_equal "success", result.status
    assert_includes sleeps, 4
  end

  # ---- batches ----

  def test_batch_create_validates_locally
    start_server { |_r, _i| [202, {}, {}] }
    c = client
    [{}, { items: ["a"], playlist: "p" }, { playlist: "p", channel: "c" }].each do |args|
      error = assert_raises(Y::Error) { c.batches.create(**args) }
      assert_equal "INVALID_REQUEST", error.code
      assert_equal 0, error.status
    end
    assert_empty @server.requests
  end

  def test_batch_create_body_and_return_value
    start_server { |_r, _i| [202, {}, { batch: { id: "b1", status: "pending" } }] }
    batch = client.batches.create(items: ["https://youtu.be/jNQXAC9IVRw", "https://youtu.be/9bZkp7q19f0"],
                                  language: "en", name: "demo")
    assert_equal({ id: "b1", status: "pending" }, batch)
    assert_equal({ items: [{ url: "https://youtu.be/jNQXAC9IVRw" }, { url: "https://youtu.be/9bZkp7q19f0" }],
                   language: "en", name: "demo" }, @server.requests.first.json)

    client.batches.create(channel: "@zoo", limit: 3)
    assert_equal({ channel: "@zoo", limit: 3 }, @server.requests.last.json)
  end

  def test_batch_wait_polls_until_completed
    start_server do |_r, i|
      [200, {}, { batch: { id: "b1", status: i < 2 ? "processing" : "completed" }, items: [] }]
    end
    result = client.batches.wait("b1", poll_interval: 1)
    assert_equal "completed", result[:batch][:status]
    assert_equal 3, @server.requests.size
    assert_equal [1, 1], sleeps
  end

  def test_batch_wait_returns_failed_batches
    start_server { |_r, _i| [200, {}, { batch: { id: "b1", status: "failed" }, items: [] }] }
    assert_equal "failed", client.batches.wait("b1")[:batch][:status]
  end

  def test_batch_wait_times_out
    start_server { |_r, _i| [200, {}, { batch: { id: "b1", status: "processing" }, items: [] }] }
    c = Y::Client.new(api_key: "ytt_test", base_url: @server.url)
    error = assert_raises(Y::Error) { c.batches.wait("b1", timeout: 0.2, poll_interval: 0.05) }
    assert_equal "TIMEOUT", error.code
  end
end
