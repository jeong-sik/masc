open Alcotest
open Masc

module Meter = Keeper_turn_meter

let at_seconds seconds = Mtime.of_uint64_ns (Int64.mul (Int64.of_int seconds) 1_000_000_000L)
let started = at_seconds 1_000

let sample ?(cache_read = Some 0) ?(write = Some 0) ?(cost = Some 0.0) ~input ~output ()
  : Keeper_usage_resolution.sample
  =
  { input_tokens = input
  ; output_tokens = output
  ; cache_creation_input_tokens = write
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

let test_only_a_complete_read_can_report_a_full_hit () =
  let reading ~input read =
    let meter = observe_all [
      Some (sample ~input ~output:1 ~cache_read:(Some read) ~write:None ())
    ] in
    match Meter.last_request_cache meter with
    | Meter.Percent percent -> percent, render meter
    | Unknown | Empty_input -> fail "positive input with an observed read has a share"
  in
  let example ~input read expected =
    let percent, line = reading ~input read in
    check bool "100 percent requires equal counts" (input = read) (Float.equal percent 100.);
    check bool "0 percent requires no reads" (read = 0) (Float.equal percent 0.);
    check bool expected true (Astring.String.is_infix ~affix:("(cache " ^ expected ^ ")") line)
  in
  example ~input:1_000 999 "99.9%";
  example ~input:100_000 1 "<0.01%";
  example ~input:100_000 99_999 ">99.99%";
  example ~input:max_int (max_int - 1) ">99.99%";
  example ~input:max_int max_int "100%";
  example ~input:1_000 0 "0%";
  let percent, _ = reading ~input:1_049_763 698_259 in
  check (float 0.00001) "inclusive input" 66.51587 percent
;;

let test_conflicting_counts_never_reuse_a_prior_hit () =
  let before = observe_all [ Some (sample ~input:100 ~cache_read:(Some 100) ~output:3 ()) ] in
  let after sample = Meter.observe before ~model:"second" sample in
  let request ~input ~read ~write =
    after (Some (sample ~input ~output:2 ~cache_read:read ~write ()))
  in
  let unavailable meter =
    check int "every response advances one round" 3 (Meter.round meter);
    match Meter.last_request_cache meter with
    | Meter.Unknown -> ()
    | Empty_input | Percent _ -> fail "the last response has no usable partition"
  in
  List.iter (fun (read, write) ->
    let meter = request ~input:10 ~read ~write in
    unavailable meter;
    check bool "keep valid input and output" true
      (Astring.String.is_infix ~affix:"this turn 110 in / 5 out" (render meter)))
    [ None, Some 0; Some (-1), None; Some 11, None; Some 10, Some 1;
      Some 6, Some 5; Some 0, Some (-1); Some 1, Some max_int ];
  unavailable (after None);
  unavailable (request ~input:(-1) ~read:(Some 0) ~write:None);
  unavailable (after (Some (sample ~input:10 ~output:(-1) ())));
  (match Meter.last_request_cache (request ~input:0 ~read:(Some 0) ~write:None) with
   | Meter.Empty_input -> ()
   | Unknown | Percent _ -> fail "a measured empty request has no denominator");
  (match Meter.last_request_cache (request ~input:10 ~read:(Some 6) ~write:(Some 4)) with
   | Meter.Percent p -> check (float 0.) "last request, not a turn average" 60. p
   | Unknown | Empty_input -> fail "a valid partition remains readable")
;;

let test_messages_uses_only_a_checked_wire_total () =
  let read ~regular ~cached creation =
    let response = Llm_provider.Backend_anthropic.parse_response
        (`Assoc [ "id", `String "message"; "model", `String "fixture";
          "stop_reason", `String "end_turn"; "content", `List [];
          "usage", `Assoc ([ "input_tokens", `Int regular; "output_tokens", `Int 2;
                            "cache_read_input_tokens", `Int cached ] @ creation) ]) in
    check (option int) "output survives an invalid input" (Some 2)
      (Agent_core.Types.reported_tokens response).reported_output_tokens;
    let raw = Option.bind response.telemetry (fun t -> t.reported_cache_usage) in
    check (option int) "independent cache evidence remains in telemetry" (Some cached)
      (Option.bind raw (fun r -> r.cache_read_input_tokens));
    check (option int) "only a complete accounting record supplies a metered read"
      (Option.map (fun _ -> cached) response.usage)
      (Agent_core.Types.reported_cache_read_input_tokens response);
    Keeper_usage_trust.reported_usage response
  in
  List.iter (fun usage ->
    check bool "a partial observation cannot reach the meter as a pair" true
      (Option.is_none usage))
    [ read ~regular:1 ~cached:max_int [];
      read ~regular:0 ~cached:5 [ "cache_creation_input_tokens", `String "invalid" ];
      read ~regular:0 ~cached:5 [ "cache_creation_input_tokens", `Int 0;
                                  "cache_creation_input_tokens", `Int 0 ];
      read ~regular:0 ~cached:5 [ "cache_creation", `Assoc [
        "ephemeral_5m_input_tokens", `Int max_int; "ephemeral_1h_input_tokens", `Int 1 ] ] ];
  let input = Option.map (fun (u : Agent_core.Types.api_usage) -> u.input_tokens) in
  check (option int) "exact max_int remains measurable" (Some max_int)
    (input (read ~regular:0 ~cached:max_int []));
  check (option int) "both cache parts are included once" (Some 20)
    (input (read ~regular:3 ~cached:12 [ "cache_creation_input_tokens", `Int 5 ]))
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
        ; test_case "only a full hit reports 100 percent" `Quick test_only_a_complete_read_can_report_a_full_hit
        ; test_case "an unusable report replaces a hit" `Quick test_conflicting_counts_never_reuse_a_prior_hit
        ; test_case "Messages normalization cannot forge full hits" `Quick test_messages_uses_only_a_checked_wire_total
        ] )
    ]
;;
