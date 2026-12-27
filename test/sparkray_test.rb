# frozen_string_literal: true

require "minitest/autorun"
require "json"
require "socket"
require "sparkray"

# Minimal in-process HTTP server using stdlib TCPServer so tests run with zero external gems.
class MockHTTPServer
  attr_reader :base_url, :requests

  def initialize(&handler)
    @handler = handler
    @requests = []
    @server = TCPServer.new("127.0.0.1", 0)
    @port = @server.addr[1]
    @base_url = "http://127.0.0.1:#{@port}"
    @running = true
    @thread = Thread.new { serve_loop }
  end

  def close
    @running = false
    @server.close unless @server.closed?
    @thread.join(2)
  end

  private

  def serve_loop
    while @running
      begin
        socket = @server.accept
      rescue IOError, Errno::EBADF
        break
      end
      handle_connection(socket)
    end
  end

  def handle_connection(socket)
    request_line = socket.gets
    return if request_line.nil?

    method, path, = request_line.strip.split(" ", 3)
    headers = {}
    while (line = socket.gets)
      line = line.strip
      break if line.empty?

      key, value = line.split(":", 2)
      headers[key.downcase] = value.strip if key && value
    end

    content_length = headers["content-length"].to_i
    body = content_length.positive? ? socket.read(content_length) : ""
    req = { method: method, path: path, headers: headers, body: body }
    @requests << req

    status, resp_headers, resp_body = @handler.call(req)
    payload = resp_body.is_a?(String) ? resp_body : JSON.generate(resp_body)
    resp_headers = { "Content-Type" => "application/json" }.merge(resp_headers || {})
    resp_headers["Content-Length"] = payload.bytesize.to_s
    resp_headers["Connection"] = "close"

    socket.write("HTTP/1.1 #{status} OK\r\n")
    resp_headers.each { |k, v| socket.write("#{k}: #{v}\r\n") }
    socket.write("\r\n")
    socket.write(payload)
  ensure
    socket&.close
  end
end

class SparkRayClientTest < Minitest::Test
  def test_missing_api_key_raises
    assert_raises(SparkRay::ConfigurationError) do
      SparkRay::Client.new(api_key: "   ")
    end
  end

  def test_list_models
    server = MockHTTPServer.new do |req|
      assert_equal "GET", req[:method]
      assert_equal "/v1/models", req[:path]
      assert_equal "Bearer sk-sr-test", req[:headers]["authorization"]
      [200, {}, { object: "list", data: [{ id: "bytedance/seedream-5.5/text-to-image" }] }]
    end

    client = SparkRay::Client.new(api_key: "sk-sr-test", base_url: server.base_url)
    res = client.list_models
    assert_equal "bytedance/seedream-5.5/text-to-image", res["data"][0]["id"]
  ensure
    server&.close
  end

  def test_create_chat_completion
    server = MockHTTPServer.new do |req|
      assert_equal "POST", req[:method]
      assert_equal "/v1/chat/completions", req[:path]
      sent = JSON.parse(req[:body])
      assert_equal "openai/gpt-5-mini/chat", sent["model"]
      [200, {}, {
        id: "chatcmpl_1",
        choices: [{ index: 0, message: { role: "assistant", content: "Hello from Ruby" } }],
        usage: { total_tokens: 10 }
      }]
    end

    client = SparkRay::Client.new(api_key: "sk-sr-test", base_url: server.base_url)
    res = client.create_chat_completion(
      model: "openai/gpt-5-mini/chat",
      messages: [{ role: "user", content: "Hi" }]
    )
    assert_equal "Hello from Ruby", res.dig("choices", 0, "message", "content")
  ensure
    server&.close
  end

  def test_quote_and_spend_guard
    eval_ok = SparkRay::SpendGuard.evaluate_quote(
      { "currency" => "USD", "amountUsd" => "0.020000000", "maxAmountUsd" => "0.035000000" },
      max_cost_usd: "0.05"
    )
    assert_equal "0.020000000", eval_ok.amount_usd
    assert_equal "0.035000000", eval_ok.worst_case_usd

    assert_raises(SparkRay::BudgetExceededError) do
      SparkRay::SpendGuard.evaluate_quote(
        { "currency" => "USD", "amountUsd" => "0.020000000", "maxAmountUsd" => "0.080000000" },
        max_cost_usd: "0.05"
      )
    end

    assert_raises(SparkRay::QuoteUnusableError) do
      SparkRay::SpendGuard.evaluate_quote({ "currency" => "USD" }, max_cost_usd: "0.50")
    end
  end

  def test_create_guarded_task_and_wait
    poll_count = 0
    server = MockHTTPServer.new do |req|
      case [req[:method], req[:path]]
      when ["POST", "/api/v1/jobs/quote"]
        [200, {}, { code: 200, data: { currency: "USD", amountUsd: "0.020000000" } }]
      when ["POST", "/v1/tasks"]
        assert_equal "idem-ruby-1", req[:headers]["idempotency-key"]
        sent = JSON.parse(req[:body])
        assert_equal "0.020000000", sent["expectedCost"]
        [202, {}, { taskId: "tsk_ruby_1", state: "queued", estimatedCost: "0.020000000" }]
      when ["GET", "/v1/tasks/tsk_ruby_1"]
        poll_count += 1
        if poll_count == 1
          [200, {}, { taskId: "tsk_ruby_1", state: "running", settled: false }]
        else
          [200, {}, { taskId: "tsk_ruby_1", state: "succeeded", settled: true, cost: "0.020000000" }]
        end
      else
        [404, {}, { error: { message: "Not found" } }]
      end
    end

    client = SparkRay::Client.new(api_key: "sk-sr-test", base_url: server.base_url)
    guarded = client.create_guarded_task(
      model: "bytedance/seedream-5.5/text-to-image",
      input: { prompt: "a graphite desk" },
      max_cost_usd: "0.05",
      idempotency_key: "idem-ruby-1"
    )
    assert_equal "tsk_ruby_1", guarded[:task]["taskId"]

    record = client.wait_for_task("tsk_ruby_1", poll_interval: 0.01, timeout: 5.0)
    assert_equal "succeeded", record["state"]
    assert_equal "0.020000000", record["cost"]
    assert_equal 2, poll_count
  ensure
    server&.close
  end

  def test_api_error_preserves_status_and_request_id
    server = MockHTTPServer.new do |_req|
      [401, { "x-request-id" => "req_ruby_401" }, { error: { message: "Unauthorized key" } }]
    end

    client = SparkRay::Client.new(api_key: "sk-sr-bad", base_url: server.base_url)
    err = assert_raises(SparkRay::APIError) { client.list_models }
    assert_equal 401, err.status
    assert_equal "req_ruby_401", err.request_id
    assert_equal "Unauthorized key", err.message
  ensure
    server&.close
  end
end
