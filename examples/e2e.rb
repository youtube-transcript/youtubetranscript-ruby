# frozen_string_literal: true

# End-to-end check against a running API (SPEC.md section 5).
#   YTT_API_KEY=ytt_... ruby -Ilib examples/e2e.rb
require "youtubetranscript_net"

VIDEO_URL = "https://www.youtube.com/watch?v=jNQXAC9IVRw"

def step(name)
  yield
  puts "ok #{name}"
rescue StandardError => e
  warn "FAIL #{name}: #{e.class}: #{e.message}"
  exit 1
end

def check(condition, message)
  raise message unless condition
end

def expect_error(code, status)
  yield
  raise "expected #{code}, got no error"
rescue YouTubeTranscriptNet::Error => e
  check(e.code == code, "expected code #{code}, got #{e.code}")
  check(e.status == status, "expected status #{status}, got #{e.status}") if status
  e
end

client = YouTubeTranscriptNet::Client.new

step("usage") { check(client.account.usage.dig(:credits, :available).is_a?(Numeric), "credits.available") }
step("info") { check(!client.transcripts.info(VIDEO_URL)[:title].to_s.empty?, "title") }
step("get json") do
  result = client.transcripts.get("jNQXAC9IVRw")
  check(result.status == "success", "status")
  check(!result.transcript.segments.empty?, "segments")
  check(!result.transcript.segments.first.start.nil?, "start")
end
step("get text") do
  check(!client.transcripts.get("https://youtu.be/jNQXAC9IVRw", format: "text").text.to_s.empty?, "text")
end
step("download srt/vtt") do
  check(client.transcripts.download("jNQXAC9IVRw", "srt").include?("-->"), "srt")
  check(client.transcripts.download("jNQXAC9IVRw", "vtt").start_with?("WEBVTT"), "vtt")
end
step("list") do
  page = client.transcripts.list(page_size: 5)
  check(page[:transcripts].is_a?(Array) && page[:total] >= 1, "list")
end
step("batch create/wait/export/delete") do
  batch = client.batches.create(items: [VIDEO_URL, "https://youtu.be/9bZkp7q19f0"])
  done = client.batches.wait(batch[:id], poll_interval: 2)
  check(done.dig(:batch, :status) == "completed", "status #{done.dig(:batch, :status)}")
  check(client.batches.export(batch[:id]).start_with?("PK"), "zip")
  check(client.batches.delete(batch[:id])[:removed] == true, "delete")
end
step("errors") do
  err = expect_error("INVALID_VIDEO", 400) { client.transcripts.get("https://www.youtube.com/watch?v=xxxxxxxxxxx") }
  check(!err.request_id.to_s.empty?, "request_id")
  bad = YouTubeTranscriptNet::Client.new(api_key: "ytt_#{'A' * 43}")
  expect_error("INVALID_API_KEY", 401) { bad.account.usage }
end
step("missing key") do
  saved = ENV.delete("YTT_API_KEY")
  begin
    expect_error("API_KEY_REQUIRED", 0) { YouTubeTranscriptNet::Client.new }
  ensure
    ENV["YTT_API_KEY"] = saved
  end
end
