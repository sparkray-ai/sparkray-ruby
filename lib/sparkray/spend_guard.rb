# frozen_string_literal: true

require "bigdecimal"

module SparkRay
  # Exact decimal USD spend-cap validation.
  module SpendGuard
    WIRE_DECIMAL = /\A\d+(?:\.\d{1,9})?\z/

    QuoteEvaluation = Struct.new(:amount_usd, :worst_case_usd, :max_cost_usd, keyword_init: true)

    module_function

    def parse_decimal_usd(value)
      return nil unless value.is_a?(String) && WIRE_DECIMAL.match?(value)

      BigDecimal(value)
    end

    def evaluate_quote(quote, max_cost_usd: nil)
      cap_decimal = nil
      unless max_cost_usd.nil?
        cap_str = max_cost_usd.to_s
        cap_decimal = parse_decimal_usd(cap_str)
        if cap_decimal.nil? || cap_decimal <= 0
          raise ArgumentError, "max_cost_usd must be a positive decimal USD string (up to 9 fractional digits)"
        end
      end

      raise QuoteUnusableError.new("invalid_response", quote) unless quote.is_a?(Hash)

      currency = quote["currency"] || quote[:currency]
      if !currency.nil? && currency != "USD"
        raise QuoteUnusableError.new("unsupported_currency", quote)
      end

      raw_amount = quote["amountUsd"] || quote[:amountUsd] || quote["amount"] || quote[:amount]
      if raw_amount.nil? || raw_amount == ""
        raise QuoteUnusableError.new("missing_amount", quote)
      end

      amount_decimal = parse_decimal_usd(raw_amount)
      raise QuoteUnusableError.new("malformed_amount", quote) if amount_decimal.nil?
      raise QuoteUnusableError.new("non_positive_amount", quote) if amount_decimal <= 0

      worst_case_usd = raw_amount
      worst_case_decimal = amount_decimal

      max_amount = quote["maxAmountUsd"] || quote[:maxAmountUsd]
      if max_amount.is_a?(String)
        max_decimal = parse_decimal_usd(max_amount)
        if !max_decimal.nil? && max_decimal > worst_case_decimal
          worst_case_decimal = max_decimal
          worst_case_usd = max_amount
        end
      end

      if !cap_decimal.nil? && worst_case_decimal > cap_decimal
        raise BudgetExceededError.new(
          worst_case_usd: worst_case_usd,
          max_cost_usd: max_cost_usd.to_s,
          quote: quote
        )
      end

      QuoteEvaluation.new(
        amount_usd: raw_amount,
        worst_case_usd: worst_case_usd,
        max_cost_usd: max_cost_usd&.to_s
      )
    end
  end
end
