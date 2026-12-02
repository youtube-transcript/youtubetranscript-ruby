# frozen_string_literal: true

require "uri"

module YouTubeTranscriptNet
  # Shared helpers for the resource classes.
  class Resource
    def initialize(requester)
      @http = requester
    end

    private

    def monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    def segment(value)
      URI.encode_www_form_component(value.to_s).gsub("+", "%20")
    end

    def bool_param(value)
      value.nil? ? nil : value.to_s
    end

    def retry_wait(error)
      [error.retry_after || 0, Requester::MAX_RETRY_AFTER].min
    end
  end

  class Transcripts < Resource
    # Gets a transcript and waits for it: POST /v1/transcript, then polls the job while it
    # is pending. Returns a TranscriptResult. Raises Error (code TIMEOUT after `timeout`
    # seconds, or the job's own error code when the job fails).
    def get(video, language: nil, format: nil, include_timestamp: nil, send_metadata: nil,
            confirm_credits: nil, timeout: 300, poll_interval: 2)
      current = post_transcript(video, language: language, format: format, include_timestamp: include_timestamp,
                                       send_metadata: send_metadata, confirm_credits: confirm_credits,
                                       wait_ms: 10_000)
      job_id = current.job_id
      deadline = monotonic + timeout
      loop do
        return current if current.is_a?(TranscriptResult)
        raise failed_job_error(current) if current.status == "failed"

        remaining = deadline - monotonic
        if remaining <= 0
          raise Error.new("The transcript was not ready after #{timeout} seconds.", code: "TIMEOUT", job_id: job_id)
        end

        @http.sleeper.call([poll_interval, remaining].min)
        begin
          current = job(job_id)
        rescue Error => e
          raise unless e.status == 429

          @http.sleeper.call([retry_wait(e), [deadline - monotonic, 0].max].min)
        end
      end
    end

    # Sends the request once and returns the first answer as-is: a TranscriptResult
    # (status "success") or a Job (status "pending" / "processing").
    def submit(video, language: nil, format: nil, include_timestamp: nil, send_metadata: nil,
               confirm_credits: nil, wait_ms: nil)
      post_transcript(video, language: language, format: format, include_timestamp: include_timestamp,
                             send_metadata: send_metadata, confirm_credits: confirm_credits, wait_ms: wait_ms)
    end

    # GET /v1/transcript/job/{jobId}: a TranscriptResult once finished, otherwise a Job.
    def job(job_id)
      Models.transcript_or_job(@http.json(:get, "/v1/transcript/job/#{segment(job_id)}", retry_ok: true))
    end

    # GET /v1/transcript/info: video details and caption languages (free). Returns a Hash.
    def info(video)
      @http.json(:get, "/v1/transcript/info", query: { url: video }, retry_ok: true)
    end

    # GET /v1/library/transcripts. Returns {transcripts:, total:, page:, pageSize:, langs:}.
    def list(q: nil, lang: nil, sort: nil, page: nil, page_size: nil)
      @http.json(:get, "/v1/library/transcripts", retry_ok: true,
                                                  query: { q: q, lang: lang, sort: sort, page: page,
                                                           pageSize: page_size })
    end

    # Downloads a saved transcript as text (txt, srt, vtt, md; json also as a String).
    def download(video_id, format = "txt", language: nil)
      response = @http.execute(:get, "/v1/library/transcripts/youtube/#{segment(video_id)}/download",
                               query: { format: format, language: language }, retry_ok: true)
      response.body.to_s.dup.force_encoding(Encoding::UTF_8)
    end

    # DELETE /v1/library/transcripts/youtube/{videoId}. Returns {removed: true}.
    def delete(video_id, language: nil)
      @http.json(:delete, "/v1/library/transcripts/youtube/#{segment(video_id)}",
                 query: { language: language }, retry_ok: true)
    end

    private

    def post_transcript(video, language:, format:, include_timestamp:, send_metadata:, confirm_credits:, wait_ms:)
      body = { url: video, waitMs: wait_ms, language: language, format: format,
               includeTimestamp: include_timestamp, sendMetadata: send_metadata,
               confirmCredits: confirm_credits }.compact
      # One key per call: automatic retries reuse it, so the server never charges twice.
      headers = { "Idempotency-Key" => SecureRandom.uuid }
      Models.transcript_or_job(@http.json(:post, "/v1/transcript", body: body, headers: headers, retry_ok: true))
    end

    def failed_job_error(job)
      err = job.error.is_a?(Hash) ? job.error : {}
      Error.new(err[:message] || "The transcript job failed.", code: (err[:code] || "TRANSCRIPT_FAILED").to_s,
                                                              status: 0, details: err.empty? ? nil : err,
                                                              job_id: job.job_id)
    end
  end

  class Batches < Resource
    # POST /v1/batch with exactly one of items (array of links), playlist or channel.
    # Not retried automatically (a repeat could charge twice). Returns the batch Hash.
    def create(items: nil, playlist: nil, channel: nil, language: nil, limit: nil, name: nil)
      given = [items, playlist, channel].count { |v| !v.nil? }
      raise Error.new("Pass exactly one of items, playlist or channel.", code: "INVALID_REQUEST") if given != 1

      body = { items: items&.map { |url| { url: url } }, playlist: playlist, channel: channel,
               language: language, limit: limit, name: name }.compact
      @http.json(:post, "/v1/batch", body: body)[:batch]
    end

    # GET /v1/batch/{batchId}. Returns {batch:, items:, nextPageToken:}.
    def get(batch_id, max_results: nil, page_token: nil)
      @http.json(:get, "/v1/batch/#{segment(batch_id)}", retry_ok: true,
                                                         query: { maxResults: max_results, pageToken: page_token })
    end

    # Polls get until batch.status is completed or failed; returns the last get result.
    def wait(batch_id, timeout: 1800, poll_interval: 3)
      deadline = monotonic + timeout
      loop do
        begin
          result = get(batch_id)
          return result if %w[completed failed].include?(result.dig(:batch, :status))
        rescue Error => e
          raise unless e.status == 429

          @http.sleeper.call([retry_wait(e), [deadline - monotonic, 0].max].min)
        end
        remaining = deadline - monotonic
        if remaining <= 0
          raise Error.new("The batch was not finished after #{timeout} seconds.", code: "TIMEOUT",
                                                                                  details: { batchId: batch_id })
        end

        @http.sleeper.call([poll_interval, remaining].min)
      end
    end

    # GET /v1/batch/{batchId}/export. Returns the file as a binary String (zip bytes by default).
    def export(batch_id, format: "zip", files: nil, timestamps: nil)
      response = @http.execute(:get, "/v1/batch/#{segment(batch_id)}/export", retry_ok: true,
                                                                              query: { format: format, files: files,
                                                                                       timestamps: bool_param(timestamps) })
      response.body.to_s.dup.force_encoding(Encoding::BINARY)
    end

    # POST /v1/batch/{batchId}/retry. Not retried automatically. Returns {batch:, retried:, credits:}.
    def retry(batch_id)
      @http.json(:post, "/v1/batch/#{segment(batch_id)}/retry")
    end

    # DELETE /v1/library/batches/{batchId}. Returns {removed: true}.
    def delete(batch_id)
      @http.json(:delete, "/v1/library/batches/#{segment(batch_id)}", retry_ok: true)
    end
  end

  class Account < Resource
    # GET /v1/usage. Returns {credits: {balance:, freeToday:, available:, hasPurchased:}, batch:, limits:}.
    def usage
      @http.json(:get, "/v1/usage", retry_ok: true)
    end
  end
end
