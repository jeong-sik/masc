### Exempt

- `Io_domain.spawn_stream` now publishes a failed stream as stopped only after its `on_error` callback has returned, instead of from a switch release hook and before the callback; this closes the intermittent `on_error invoked` failure in `test/masc_tui_v2/protocol_net/test_protocol_net.ml` (io_domain_isolation_and_shutdown), and the test now delays `on_error` so the old order fails every time (#PRNUM).
