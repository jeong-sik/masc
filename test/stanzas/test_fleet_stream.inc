; The fleet stream: what each scan owes a connection, frames the terminal's own
; decoder reads, and a fleet that is scanned only when it opens or changes.

(test
 (name test_fleet_stream)
 (modules test_fleet_stream)
 (libraries masc masc_core masc_server masc.sse_wire masc_tui_protocol alcotest eio
  eio.mock yojson))
