# frozen_string_literal: true

module YouTubeTranscriptNet
  Segment = Struct.new(:text, :start, :duration, keyword_init: true)

  # A saved transcript. `raw` is the original parsed JSON (symbol keys).
  Transcript = Struct.new(
    :platform, :external_id, :lang, :origin, :title, :channel, :duration_sec, :segments, :raw,
    keyword_init: true
  )

  # A finished transcript (`status == "success"`). Unknown fields stay available in `raw`.
  TranscriptResult = Struct.new(
    :status, :job_id, :language, :format, :cached, :length_seconds, :length_text,
    :transcript, :text, :metadata, :raw,
    keyword_init: true
  ) do
    def success? = status == "success"
  end

  # A transcript that is still being made (`pending` / `processing`).
  Job = Struct.new(:status, :job_id, :stage, :error, :raw, keyword_init: true) do
    def success? = false
  end

  # Builds model objects from parsed JSON (symbol keys).
  module Models
    module_function

    def segment(hash)
      Segment.new(text: hash[:text], start: hash[:start], duration: hash[:duration])
    end

    def transcript(hash)
      return nil unless hash.is_a?(Hash)

      Transcript.new(
        platform: hash[:platform], external_id: hash[:externalId], lang: hash[:lang],
        origin: hash[:origin], title: hash[:title], channel: hash[:channel],
        duration_sec: hash[:durationSec],
        segments: (hash[:segments] || []).map { |s| segment(s) }, raw: hash
      )
    end

    def transcript_result(hash)
      TranscriptResult.new(
        status: hash[:status], job_id: hash[:jobId], language: hash[:language], format: hash[:format],
        cached: hash[:cached], length_seconds: hash[:lengthSeconds], length_text: hash[:lengthText],
        transcript: transcript(hash[:transcript]), text: hash[:text], metadata: hash[:metadata], raw: hash
      )
    end

    def job(hash)
      Job.new(status: hash[:status], job_id: hash[:jobId], stage: hash[:stage], error: hash[:error], raw: hash)
    end

    # A success body becomes a TranscriptResult, anything else a Job.
    def transcript_or_job(hash)
      hash[:status] == "success" ? transcript_result(hash) : job(hash)
    end
  end
end
