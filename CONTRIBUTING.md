# Contributing to `sparkray-ruby`

Thank you for your interest in improving the official SparkRay Ruby SDK.

## Getting Started

```bash
bundle install
bundle exec ruby -Ilib test/sparkray_test.rb
gem build sparkray.gemspec
```

## Guidelines

- Keep runtime dependencies at zero (`Net::HTTP`, `JSON`, `BigDecimal` stdlib only).
- Keep all USD spend-cap comparisons exact with `BigDecimal`.
- Add offline unit tests in `test/` for every behavioral change.

## Security

Report security issues privately per [SECURITY.md](SECURITY.md).
