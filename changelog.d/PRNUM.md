### Exempt

- Test-only: `keeper_status_route_http_contract 7` in `test_channel_gate_connector_routes` now checks that the two sandbox read routes leave the agent rate-limit bucket untouched by comparing the stored bucket (`Rate_limit.For_testing.stored_agent_global_bucket`) instead of two `remaining` readings, which refill at 20 tokens/s and failed intermittently with Expected 49 / Received 50 (#PRNUM).
