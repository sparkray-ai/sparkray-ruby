# frozen_string_literal: true

module SparkRay
  class Error < StandardError; end

  class ConfigurationError < Error; end

  class APIError < Error
    attr_reader :status, :request_id, :body

    def initialize(message, status:, request_id: nil, body: nil)
      super(message)
      @status = status
      @request_id = request_id
      @body = body
    end
  end

  class QuoteUnusableError < Error
    attr_reader :reason, :quote

    def initialize(reason, quote = nil)
      super("Quote is unusable: #{reason}")
      @reason = reason
      @quote = quote
    end
  end

  class BudgetExceededError < Error
    attr_reader :worst_case_usd, :max_cost_usd, :quote

    def initialize(worst_case_usd:, max_cost_usd:, quote: nil)
      super("Quote worst-case #{worst_case_usd} USD exceeds spend cap #{max_cost_usd} USD")
      @worst_case_usd = worst_case_usd
      @max_cost_usd = max_cost_usd
      @quote = quote
    end
  end

  class TaskFailedError < Error
    attr_reader :task_id, :record

    def initialize(task_id, message, record: nil)
      super("Task #{task_id} failed: #{message}")
      @task_id = task_id
      @record = record
    end
  end

  class WaitTimeoutError < Error
    attr_reader :task_id

    def initialize(task_id)
      super("Timed out waiting for task #{task_id}")
      @task_id = task_id
    end
  end
end
