### Exempt

- Test-only: `test_server_route`, `test_dashboard_http_core` and `test_http_ingress_serving_route` now judge rate-limit charges from the stored bucket (`Rate_limit.For_testing.stored_bucket`, `checked_exactly_once`) instead of two `remaining` readings, which add the refill since the last write and can match or differ with no charge (#PRNUM).
