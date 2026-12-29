# SparkRay Ruby SDK (`sparkray`)

Official zero-dependency Ruby SDK for [SparkRay](https://sparkray.ai) — run image, video, audio, and language models behind one API with direct USD pay-as-you-go metering.

- [Website](https://sparkray.ai) · [Documentation](https://sparkray.ai/docs) · [Models](https://sparkray.ai/models) · [Status](https://status.sparkray.ai)
- Zero runtime dependencies (Ruby standard library `Net::HTTP` + `BigDecimal`).
- Supports Ruby 3.1+.
- Exact `BigDecimal` USD spend-cap validation before paid task submission.

## Installation

```bash
gem install sparkray
```

Or in your `Gemfile`:

```ruby
gem "sparkray", "~> 0.1.0"
gem "bigdecimal" # Required under Bundler on Ruby 3.4 and later.
```

## Quick Start

Create a key in the [SparkRay Console](https://sparkray.ai/console/keys) and export `SPARKRAY_API_KEY`:

```bash
export SPARKRAY_API_KEY="sk-sr-..."
```

### 1. List Models (Free)

```ruby
require "sparkray"

client = SparkRay::Client.new # reads SPARKRAY_API_KEY
models = client.list_models
models["data"].first(10).each { |m| puts m["id"] }
```

### 2. Quote and Run with a USD Spend Cap

```ruby
result = client.create_guarded_task(
  model: "bytedance/seedream-5.5/text-to-image",
  input: { prompt: "a paper boat on a graphite desk" },
  max_cost_usd: "0.05"
)

record = client.wait_for_task(result[:task]["taskId"])
puts "Settled for #{record['cost']} USD"
```

### 3. OpenAI-Compatible Chat Completions

```ruby
completion = client.create_chat_completion(
  model: "openai/gpt-5-mini/chat",
  messages: [{ role: "user", content: "Write a haiku about Ruby." }]
)
puts completion.dig("choices", 0, "message", "content")
```

## Development

```bash
bundle install
bundle exec ruby -Ilib test/sparkray_test.rb
gem build sparkray.gemspec
```

## License

MIT — see [LICENSE](LICENSE).
