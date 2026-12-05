open Alcotest
open Masc

module Meter = Keeper_turn_meter

let at_seconds seconds = Mtime.of_uint64_ns (Int64.mul (Int64.of_int seconds) 1_000_000_000L)
let started = at_seconds 1_000

let sample ?(cache_read = Some 0) ?(cost = Some 0.0) ~input ~output ()
  : Keeper_usage_resolution.sample
  =
  { input_tokens = input
  ; output_tokens = output
  ; cache_creation_input_tokens = Some 0
  ; cache_read_input_tokens = cache_read
  ; cost_usd = cost
  }
;;

let observe_all samples =
  List.fold_left
    (fun meter usage -> Meter.observe meter ~model:"model-fixture" usage)
    (Meter.start ~started)
    samples
;;

let render ?(after = 0) meter = Meter.render meter ~now:(at_seconds (1_000 + after))

(* The RFC's own example line, built from three responses. *)
let test_the_line_reads_like_the_rfc_example () =
  let meter =
    observe_all
      [ Some (sample ~input:100_000 ~output:2_000 ~cost:(Some 0.40) ())
      ; Some (sample ~input:71_200 ~output:2_100 ~cost:(Some 0.24) ())
      ; Some
          (sample
             ~input:41_200
             ~output:2_000
             ~cache_read:(Some 36_256)
             ~cost:(Some 0.20)
             ())
      ]
  in
  check
    string
    "line"
    "meter: round 4 · last request 41,200 input tokens (cache 88%) · this turn 212,400 in / \
     6,100 out · $0.84 · 3m 12s"
    (render ~after:192 meter)
;;

(* Before the first response there is no last request, and the turn has
   spent nothing: those zeros are counted, not filled in. *)
let test_the_first_round_has_no_last_request () =
  check
    string
    "line"
    "meter: round 1 · this turn 0 in / 0 out · $0.00 · 0s"
    (render (Meter.start ~started))
;;

let test_a_response_without_usage_is_unknown_not_zero () =
  let meter =
    observe_all
      [ Some (sample ~input:10_000 ~output:500 ~cost:(Some 0.05) ()); None ]
  in
  check
    string
    "line"
    "meter: round 3 · last request usage unknown · this turn 10,000 in / 500 out (usage \
     unknown for 1 of 2 requests) · cost unknown · 45s"
    (render ~after:45 meter)
;;

let test_no_reported_usage_leaves_the_totals_unknown () =
  let meter = observe_all [ None; None ] in
  check
    string
    "line"
    "meter: round 3 · last request usage unknown · this turn usage unknown · cost unknown · \
     1h 1m"
    (render ~after:3_660 meter)
;;

let test_a_missing_cost_is_unknown () =
  let meter = observe_all [ Some (sample ~input:2_000 ~output:10 ~cost:None ()) ] in
  check
    string
    "line"
    "meter: round 2 · last request 2,000 input tokens (cache 0%) · this turn 2,000 in / 10 out \
     · cost unknown · 0s"
    (render meter)
;;

let test_an_unreported_cache_count_is_unknown () =
  let meter =
    observe_all [ Some (sample ~input:2_000 ~output:10 ~cache_read:None ~cost:(Some 0.003) ()) ]
  in
  check
    string
    "line"
    "meter: round 2 · last request 2,000 input tokens (cache unknown) · this turn 2,000 in / \
     10 out · <$0.01 · 0s"
    (render meter)
;;

let test_mode_names_round_trip () =
  List.iter
    (fun raw ->
      match Meter.mode_of_string raw with
      | Some mode -> check string "round trip" raw (Meter.mode_to_string mode)
      | None -> failf "%s did not parse" raw)
    Meter.valid_mode_strings;
  check (list string) "the two names" [ "every_round"; "first_round" ] Meter.valid_mode_strings;
  List.iter
    (fun raw ->
      check bool (Printf.sprintf "%S is refused" raw) true (Meter.mode_of_string raw = None))
    [ ""; "off"; "Every_round"; "every round"; "first_round " ]
;;

let test_which_rounds_carry_the_line () =
  check bool "every_round, first" true (Meter.carried_on_round Meter.Every_round ~post_tool_round:false);
  check bool "every_round, after tools" true (Meter.carried_on_round Meter.Every_round ~post_tool_round:true);
  check bool "first_round, first" true (Meter.carried_on_round Meter.First_round ~post_tool_round:false);
  check bool "first_round, after tools" false (Meter.carried_on_round Meter.First_round ~post_tool_round:true)
;;

let () =
  run
    "keeper_turn_meter"
    [ ( "render"
      , [ test_case "the RFC example" `Quick test_the_line_reads_like_the_rfc_example
        ; test_case "first round" `Quick test_the_first_round_has_no_last_request
        ; test_case "response without usage" `Quick test_a_response_without_usage_is_unknown_not_zero
        ; test_case "no reported usage" `Quick test_no_reported_usage_leaves_the_totals_unknown
        ; test_case "missing cost" `Quick test_a_missing_cost_is_unknown
        ; test_case "unreported cache count" `Quick test_an_unreported_cache_count_is_unknown
        ] )
    ; ( "mode"
      , [ test_case "names" `Quick test_mode_names_round_trip
        ; test_case "rounds" `Quick test_which_rounds_carry_the_line
        ] )
    ]
;;
