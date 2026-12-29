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

  def test_model_and_task_ids_are_single_path_segments
    server = MockHTTPServer.new { [200, {}, {}] }
    client = SparkRay::Client.new(api_key: "test", base_url: "#{server.base_url}/proxy///")
    client.get_model("family/v 1+%")
    client.get_task("a/b ?#")
    assert_equal ["/proxy/v1/models/family%2Fv%201%2B%25", "/proxy/v1/tasks/a%2Fb%20%3F%23"],
                 server.requests.map { |req| req[:path] }
    ["", ".", ".."].each { |id| assert_raises(ArgumentError) { client.get_task(id) } }
    assert_equal 2, server.requests.length
  ensure
    server&.close
  end

  def test_blank_idempotency_keys_are_generated_per_submission
    server = MockHTTPServer.new { [202, {}, { taskId: "t" }] }
    client = SparkRay::Client.new(api_key: "test", base_url: server.base_url)
    tasks = [nil, "  "].map { |key| client.create_task(model: "m", idempotency_key: key) }
    keys = server.requests.map { |req| req[:headers]["idempotency-key"] }
    assert_equal keys, tasks.map { |task| task["idempotencyKey"] }
    assert_equal 2, keys.uniq.size
    keys.each do |key|
      assert_match(/\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/, key)
    end
  ensure
    server&.close
  end

  def test_gateway_failure_does_not_replay_create_or_display_raw_body
    server = MockHTTPServer.new { [503, { "X-SparkRay-Request-Id" => "r503" }, "<html>private details</html>"] }
    client = SparkRay::Client.new(api_key: "test", base_url: server.base_url)
    error = assert_raises(SparkRay::APIError) { client.create_task(model: "m", idempotency_key: "  reuse  ") }
    assert_equal "HTTP 503", error.message
    assert_equal "r503", error.request_id
    assert_equal ["reuse"], server.requests.map { |req| req[:headers]["idempotency-key"] }
  ensure
    server&.close
  end

  def test_diagnostics_redact_echoed_key_even_for_a_string_error
    marker = "private-test-marker"
    server = MockHTTPServer.new do |req|
      [401, {}, { error: "invalid #{req[:headers]['authorization']}" }]
    end
    client = SparkRay::Client.new(api_key: marker, base_url: server.base_url)
    error = assert_raises(SparkRay::APIError) { client.list_models }
    assert_equal 401, error.status
    assert_includes error.message, "invalid"
    refute_includes error.to_s, marker
    refute_includes client.inspect, marker
  ensure
    server&.close
  end

  def test_quote_rejection_in_a_success_response_cannot_trigger_a_paid_call
    server = MockHTTPServer.new do
      [200, {}, { code: 429, msg: "try later", data: { amountUsd: "0.01", currency: "USD" } }]
    end
    client = SparkRay::Client.new(api_key: "test", base_url: server.base_url)
    error = assert_raises(SparkRay::APIError) { client.create_guarded_task(model: "m", max_cost_usd: "0.05") }
    assert_equal "try later", error.message
    assert_equal ["/api/v1/jobs/quote"], server.requests.map { |req| req[:path] }
  ensure
    server&.close
  end

  def test_expired_wait_does_not_start_a_poll
    server = MockHTTPServer.new { [200, {}, { state: "running" }] }
    client = SparkRay::Client.new(api_key: "test", base_url: server.base_url)
    error = assert_raises(SparkRay::WaitTimeoutError) { client.wait_for_task("resume", timeout: 0) }
    assert_equal "resume", error.task_id
    assert_empty server.requests
  ensure
    server&.close
  end

  def test_failed_poll_preserves_the_task_and_redacts_the_message
    server = MockHTTPServer.new do
      [200, {}, { state: "failed", error: { message: "rejected private-test-marker" } }]
    end
    client = SparkRay::Client.new(api_key: "private-test-marker", base_url: server.base_url)
    error = assert_raises(SparkRay::TaskFailedError) { client.wait_for_task("task-7") }
    assert_equal "task-7", error.task_id
    assert_equal "failed", error.record["state"]
    refute_includes error.message, "private-test-marker"
    assert_equal 1, server.requests.length
  ensure
    server&.close
  end
end
