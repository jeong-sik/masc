; The MSX worker's observation sound as the host keeps it: a clip is a WAV
; file, a silent move writes none, and a move too big for the reply limit
; keeps its newest samples (RFC "The DOS and MSX viewers play the sound each
; move made", checks 1, 7 and 8).
(test
 (name test_msx_worker_sound)
 (modules test_msx_worker_sound)
 (libraries masc.machine_worker_observation masc.machine_checkpoint masc_test_deps masc.msx_worker masc.msx_lane masc.machine_observation_packet
  masc.machine_configuration masc.lane_addon_call_context
  mcp_protocol mcp_protocol.eio eio eio_main eio.unix yojson unix alcotest ocaml-msx.msx))
