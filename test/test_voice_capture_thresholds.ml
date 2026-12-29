(** Voice capture threshold invariants.

    Checks the hysteresis ordering of {!Voice_config.default_capture}'s two
    RMS margins ([0.0 < speech_margin_db < trigger_margin_db]) so starting
    and ending speech remain two distinct thresholds above room tone, and
    the dB/amplitude conversion round-trip including zero amplitude. *)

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
let test_speech_margin_hysteresis_order () =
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
            test_speech_margin_hysteresis_order
        ] )
    ; ( "levels"
      , [ test_case "dB and amplitude round trip" `Quick test_db_and_amplitude_round_trip ] )
    ]
;;
