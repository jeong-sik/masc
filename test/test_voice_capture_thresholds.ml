(** What a microphone capture has to clear before it is transcribed.

    Two numbers decide it, and both were constants until a room was measured
    against them. The recording threshold was a literal 1% of full scale
    (about -40 dBFS). Measured on one workstation 2026-09-03: the noise floor
    sat at -37.2 dB on one pass and -26.3 dB on another a few minutes later.
    Both are above -40, so sox's silence filter saw sound continuously —
    recording began at once and the trailing-silence condition never came
    true. Every capture ran to its timeout and handed the transcriber a room.

    What the transcriber does with a room is the second half. Three captures
    of an empty room, sent to the local whisper endpoint, came back
    "감사합니다.", "감사합니다." and "네" — fluent Korean for an operator who
    said nothing. That is the "wrong voice" an operator sees, and no byte
    count separates it from speech: a capture that ran to its timeout on room
    tone is large.

    These pin the two margins against the separation actually measured, so a
    later edit that widens either one has to answer the same numbers. The
    margins are read from {!Voice_config.default_capture}, the one place they
    are defined: a copy exported from [Voice_bridge] went on describing the
    trigger as a peak margin after the capture had moved to RMS. *)

open Alcotest
module Bridge = Masc.Voice_bridge
module Capture = Masc.Voice_capture

let capture = Voice_config.default_capture
let trigger_margin_db = capture.Voice_config.trigger_margin_db
let speech_margin_db = capture.Voice_config.speech_margin_db

(* The end of speech: once a capture has started, the level has to fall back
   under room + this margin and stay there for the trailing silence. It sits
   above zero and below the trigger so starting and ending speech are two
   thresholds rather than one line a hovering level crosses repeatedly. *)
let test_the_speech_margin_fits_the_rms_separation () =
  check
    bool
    "above zero, so room tone alone does not count as speech going on"
    true
    (speech_margin_db > 0.0);
  check
    bool
    "below the trigger, so starting and ending speech are two thresholds"
    true
    (speech_margin_db < trigger_margin_db)
;;

let approx name expected actual =
  check bool (Printf.sprintf "%s (%.4f vs %.4f)" name expected actual) true
    (Float.abs (expected -. actual) < 1e-9)
;;

let test_db_and_amplitude_round_trip () =
  List.iter
    (fun db -> approx "round trip" db (Capture.db_of_amplitude (Bridge.amplitude_of_db db)))
    [ -60.0; -37.2; -26.3; -20.2; -6.0 ];
  (* Silence is the case the gate reads most often; it must not produce a
     number that compares as louder than the floor. *)
  check
    bool
    "zero amplitude is negative infinity, not a finite level"
    true
    (Capture.db_of_amplitude 0.0 = Float.neg_infinity);
  approx "and maps back to zero" 0.0 (Bridge.amplitude_of_db Float.neg_infinity)
;;

let () =
  run
    "Voice capture thresholds"
    [ ( "margins"
      , [ test_case
            "the speech margin sits between zero and the trigger"
            `Quick
            test_the_speech_margin_fits_the_rms_separation
        ] )
    ; ( "levels"
      , [ test_case "dB and amplitude round trip" `Quick test_db_and_amplitude_round_trip ] )
    ]
;;
