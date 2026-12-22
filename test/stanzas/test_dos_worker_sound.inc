; The DOS worker's observation sound as the host keeps it: a clip is a WAV
; file, a silent move writes none, and a move too big for the reply limit
; keeps its newest samples (RFC "The DOS and MSX viewers play the sound each
; move made", checks 1, 7 and 8).
(test
 (name test_dos_worker_sound)
 (modules test_dos_worker_sound)
 (libraries masc.machine_worker_observation masc.machine_checkpoint masc_test_deps masc.dos_worker masc.dos_lane masc.machine_observation_packet
  mcp_protocol mcp_protocol.eio yojson unix))
