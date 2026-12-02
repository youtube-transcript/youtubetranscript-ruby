# frozen_string_literal: true

$LOAD_PATH.unshift File.expand_path("../lib", __dir__)

require "minitest/autorun"
require "socket"
require "json"
require "youtubetranscript_net"

# A tiny HTTP/1.1 server on a random local port. The handler receives each parsed request
# and returns [status, headers, body] (a Hash body is sent as JSON), or :hang to never answer.
class FakeServer
  Request = Struct.new(:method, :path, :headers, :body) do
    def json = JSON.parse(body, symbolize_names: true)
    def route = "#{method} #{path.split("?").first}"
    def query = URI.decode_www_form(path.split("?", 2)[1].to_s).to_h
  end

  attr_reader :requests, :port

  def initialize(&handler)
    @handler = handler
    @requests = []
    @mutex = Mutex.new
    @sockets = []
    @server = TCPServer.new("127.0.0.1", 0)
    @port = @server.addr[1]
    @thread = Thread.new { accept_loop }
  end

  def url = "http://127.0.0.1:#{@port}"

  def stop
    @server.close unless @server.closed?
    @mutex.synchronize { @sockets.each { |s| s.close unless s.closed? } }
    @thread.kill
  end

  private

  def accept_loop
    loop do
      socket = @server.accept
      @mutex.synchronize { @sockets << socket }
      Thread.new(socket) { |s| serve(s) }
    end
  rescue IOError, Errno::EBADF
    nil
  end

  def serve(socket)
    request = read_request(socket)
    return unless request

    index = @mutex.synchronize do
      @requests << request
      @requests.size - 1
    end
    result = @handler.call(request, index)
    if result == :hang
      sleep
    else
      write_response(socket, *result)
    end
  rescue IOError, SystemCallError
    nil
  ensure
    socket.close unless socket.closed?
  end

  def read_request(socket)
    line = socket.gets
    return nil unless line

    method, path, = line.split(" ")
    headers = {}
    while (header = socket.gets) && header != "\r\n"
      name, value = header.split(":", 2)
      headers[name.downcase] = value.strip
    end
    body = headers["content-length"] ? socket.read(headers["content-length"].to_i) : ""
    Request.new(method, path, headers, body)
  end

  def write_response(socket, status, headers, body)
    payload = body.is_a?(Hash) || body.is_a?(Array) ? JSON.generate(body) : body.to_s
    headers = { "Content-Type" => "application/json" }.merge(headers || {}) if body.is_a?(Hash) || body.is_a?(Array)
    head = +"HTTP/1.1 #{status} X\r\nContent-Length: #{payload.bytesize}\r\nConnection: close\r\n"
    (headers || {}).each { |k, v| head << "#{k}: #{v}\r\n" }
    socket.write("#{head}\r\n")
    socket.write(payload.b)
  end
end

module ClientHelper
  def start_server(&handler)
    @server = FakeServer.new(&handler)
  end

  def teardown
    @server&.stop
  end

  # A client with a fake sleeper; `sleeps` collects every wait.
  def client(**opts)
    @sleeps = []
    YouTubeTranscriptNet::Client.new(api_key: "ytt_test", base_url: @server.url,
                                     sleeper: ->(s) { @sleeps << s }, **opts)
  end

  def sleeps = @sleeps

  SUCCESS_BODY = {
    status: "success", jobId: "11111111-1111-4111-8111-111111111111", cached: false, language: "en",
    format: "json", lengthSeconds: 19, lengthText: "0:19", extra: "kept",
    transcript: { platform: "youtube", externalId: "jNQXAC9IVRw", lang: "en", origin: "original",
                  title: "Me at the zoo", channel: "jawed", durationSec: 19,
                  segments: [{ text: "All right, so here we are", start: 1.2, duration: 2.1 }] }
  }.freeze

  JOB_ID = "22222222-2222-4222-8222-222222222222"
end
