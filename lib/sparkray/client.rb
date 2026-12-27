# frozen_string_literal: true

require "json"
require "net/http"
require "securerandom"
require "uri"

module SparkRay
  # Zero-dependency Net::HTTP client for the SparkRay API.
  class Client
    DEFAULT_BASE_URL = "https://api.sparkray.ai"
    TERMINAL_STATES = %w[succeeded completed failed canceled cancelled expired].freeze

    attr_reader :base_url, :timeout

    def initialize(api_key: ENV["SPARKRAY_API_KEY"], base_url: DEFAULT_BASE_URL, timeout: 30)
      @api_key = api_key.to_s.strip
      raise ConfigurationError, "Missing SparkRay API key (set SPARKRAY_API_KEY or pass api_key:)" if @api_key.empty?

      @base_url = base_url.to_s.sub(%r{/+\z}, "")
      @timeout = timeout
    end

    # GET /v1/models (free, read-only)
    def list_models
      request("GET", "/v1/models")
    end

    # GET /v1/models/{encodedModel}
    def get_model(model_id)
      encoded = URI.encode_www_form_component(model_id.to_s)
      request("GET", "/v1/models/#{encoded}")
    end

    # POST /v1/chat/completions
    def create_chat_completion(model:, messages:, temperature: nil, max_tokens: nil, stream: nil)
      payload = { model: model, messages: messages }
      payload[:temperature] = temperature unless temperature.nil?
      payload[:max_tokens] = max_tokens unless max_tokens.nil?
      payload[:stream] = stream unless stream.nil?
      request("POST", "/v1/chat/completions", body: payload)
    end

    # POST /api/v1/jobs/quote (free, read-only)
    def quote_job(model:, input: {})
      raw = request("POST", "/api/v1/jobs/quote", body: { model: model, input: input })
      raw.is_a?(Hash) && raw["data"].is_a?(Hash) ? raw["data"] : raw
    end

    # POST /v1/tasks (paid)
    def create_task(model:, input: {}, expected_cost: nil, idempotency_key: nil)
      key = (idempotency_key || SecureRandom.uuid).to_s
      payload = { model: model, input: input }
      payload[:expectedCost] = expected_cost unless expected_cost.nil?

      res = request("POST", "/v1/tasks", body: payload, headers: { "Idempotency-Key" => key })
      res.is_a?(Hash) ? res.merge("idempotencyKey" => res["idempotencyKey"] || key) : res
    end

    # Quote -> verify exact BigDecimal spend cap -> submit POST /v1/tasks with expectedCost
    def create_guarded_task(model:, input: {}, max_cost_usd:, idempotency_key: nil)
      cap = SpendGuard.parse_decimal_usd(max_cost_usd.to_s)
      if cap.nil? || cap <= 0
        raise ArgumentError, "max_cost_usd must be a positive decimal USD string"
      end

      quote = quote_job(model: model, input: input)
      evaluation = SpendGuard.evaluate_quote(quote, max_cost_usd: max_cost_usd)
      task = create_task(
        model: model,
        input: input,
        expected_cost: evaluation.amount_usd,
        idempotency_key: idempotency_key
      )
      { quote: quote, evaluation: evaluation, task: task }
    end

    # GET /v1/tasks/{taskId}
    def get_task(task_id)
      encoded = URI.encode_www_form_component(task_id.to_s)
      request("GET", "/v1/tasks/#{encoded}")
    end

    # Poll GET /v1/tasks/{taskId} until terminal state or timeout
    def wait_for_task(task_id, poll_interval: 2.0, timeout: 120.0)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
      loop do
        record = get_task(task_id)
        state = record["state"].to_s.downcase
        if TERMINAL_STATES.include?(state) || record["settled"] == true
          if state == "failed"
            msg = record.dig("error", "message") || "Task failed"
            raise TaskFailedError.new(task_id, msg, record: record)
          end
          return record
        end

        if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
          raise WaitTimeoutError, task_id
        end

        sleep(poll_interval)
      end
    end

    private

    def request(method, path, body: nil, headers: {})
      uri = URI.parse("#{@base_url}#{path}")
      http = Net::HTTP.new(uri.host, uri.port)
      http.use_ssl = uri.scheme == "https"
      http.open_timeout = @timeout
      http.read_timeout = @timeout

      req = case method
            when "GET" then Net::HTTP::Get.new(uri.request_uri)
            when "POST" then Net::HTTP::Post.new(uri.request_uri)
            when "DELETE" then Net::HTTP::Delete.new(uri.request_uri)
            else raise ArgumentError, "Unsupported HTTP method: #{method}"
            end

      req["Authorization"] = "Bearer #{@api_key}"
      req["Accept"] = "application/json"
      req["User-Agent"] = "sparkray-ruby/#{VERSION}"
      headers.each { |k, v| req[k] = v }

      unless body.nil?
        req["Content-Type"] = "application/json"
        req.body = JSON.generate(body)
      end

      res = http.request(req)
      status = res.code.to_i
      request_id = res["x-request-id"]
      parsed = parse_json_safe(res.body)

      unless status >= 200 && status < 300
        message = if parsed.is_a?(Hash)
                    parsed.dig("error", "message") || parsed["message"] || res.body
                  else
                    res.body
                  end
        raise APIError.new(
          message.to_s.empty? ? "HTTP #{status}" : message.to_s,
          status: status,
          request_id: request_id,
          body: parsed
        )
      end

      parsed
    end

    def parse_json_safe(raw)
      return {} if raw.nil? || raw.strip.empty?

      JSON.parse(raw)
    rescue JSON::ParserError
      raw
    end
  end
end
