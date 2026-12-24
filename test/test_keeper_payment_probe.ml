open Alcotest
module Window = Runtime_quota_window
module Refusal = Runtime_credential_refusal
module Probe = Masc.Keeper_scope_probe
module Http_error = Llm_provider.Http_error
module Fixture = Exact_output_fixture

let provider = "payment-fixture"
let now = Unix.gettimeofday
let scope = Window.scope_of_credential ~provider_id:provider None

let isolated f () =
  let clear () =
    Window.reset_for_testing ();
    Refusal.note_answered ~scope
  in
  clear ();
  Fun.protect ~finally:clear f
;;

let candidate () =
  Runtime_candidate_backpressure.create_candidate
    ~binding:(Http_binding_unavailable "payment-fixture")

let attempt ?(at = now) ?(candidate = candidate ())
    ?(waiting_error = fun ~release_at:_ -> fail "unexpected provider wait") ~probe send =
  Probe.around_attempt ~now:at ~result_time:at ~scope ~candidate ~waiting_error ~probe ~send
    ~error_of:(function Ok _ -> None | Error error -> Some error)
    ~skipped:(fun error -> Error error)
;;

let payment () = Window.note_observed_exhausted ~scope ~source:Window.Payment_refused

let test_observation_and_live_clocks () =
  let unknown = Agent_core.Error.Api
      (Agent_core.Retry.InvalidRequest
         { message = "refused"; reason = Agent_core.Retry.Unknown_invalid_request }) in
  let candidate = candidate () in
  let run probe send =
    Probe.around_attempt ~now:(fun () -> 40.) ~result_time:(fun () -> 30.) ~scope ~candidate
      ~waiting_error:(fun ~release_at:_ -> fail "the provider hold has elapsed")
      ~probe ~send ~error_of:(function Ok _ -> None | Error error -> Some error)
      ~skipped:(fun error -> Error error) in
  let result = run (fun () -> fail "unexpected probe") (fun () -> Error unknown) in
  check bool "the refusal reached the caller" true (Result.is_error result);
  check (option (float 0.)) "the original refusal time" (Some 30.)
    (Option.map snd (Refusal.refused ~scope));
  let result = run (fun () ->
    Runtime_candidate_backpressure.note_rate_limit_at ~candidate ~noted_at:30.
      ~retry_after:(Some 5.);
    Probe.Answered) (fun () -> Ok ()) in
  check bool "the live clock admits the call after the deadline" true (Result.is_ok result)
;;

let test_probe_preserves_refusal_order () =
  List.iter (fun (at, survives) ->
    List.iter (fun asks_later ->
      let key = Window.scope_of_credential
          ~provider_id:(Printf.sprintf "probe-%b-%f" asks_later at) None in
      let refuse at why =
        Window.note_observed_exhausted_at ~scope:key ~source:Window.Payment_refused ~now:at;
        Refusal.note_refused ~scope:key ~at why in
      Window.note_read_spent_until ~scope:key ~resets_at:12.;
      ignore (Window.spent ~scope:key ~now:12.);
      refuse 13. Refusal.Refused_without_reason;
      let probe () =
        if asks_later then ignore (Window.rest ~scope:key ~now:Float.max_float);
        Probe.Answered in
      let send () =
        let saved = Refusal.For_testing.snapshot () in
        refuse at Refusal.Credential_rejected;
        check bool "the small answer retires just the observed payment" survives
          (Option.is_some (Window.observed_payment ~scope:key ~now:15.));
        check bool "a delayed credential refusal follows the same ordering" survives
          (Option.is_some (Refusal.refused ~scope:key));
        Refusal.For_testing.restore saved;
        Refusal.note_refused ~scope:key ~at Refusal.Credential_rejected;
        check bool "restoring a snapshot preserves the probe cutoff" survives
          (Option.is_some (Refusal.refused ~scope:key));
        Ok () in
      let result = Probe.around_attempt ~now:(fun () -> 15.) ~result_time:(fun () -> 15.)
          ~scope:key ~candidate:(candidate ())
          ~waiting_error:(fun ~release_at:_ -> fail "unexpected provider wait")
          ~probe ~send ~error_of:(fun _ -> None) ~skipped:(fun error -> Error error) in
      check bool "ordinary dispatch followed a successful probe" true (Result.is_ok result);
      Refusal.note_answered ~scope:key)
      [false; true])
    [11., false; 12.5, false; 13., true; 14., true]
;;

let test_no_observed_payment () =
  let ordinary ?at () =
    let result = attempt ?at ~probe:(fun () -> fail "unexpected probe") (fun () -> Ok ()) in
    check bool "ordinary send" true (Result.is_ok result)
  in
  ordinary ();
  let sibling = Window.scope_of_credential ~provider_id:"other-account" None in
  Window.note_observed_exhausted ~scope:sibling ~source:Payment_refused;
  ordinary ();
  Window.note_observed_exhausted ~scope ~source:Provider_quota_refused;
  ordinary ();
  payment ();
  (match Window.rest ~scope ~now:(now ()) with
   | Some (Observed_until ending) -> ordinary ~at:(fun () -> ending) ()
   | Some (Reset_stated _) | None -> fail "expected an observation");
  Window.note_read_without_reset ~scope;
  ordinary ();
  Window.note_exhausted ~scope ~source:Payment_refused ~resets_at:(now () +. 60.);
  ordinary ();
  Window.reset_for_testing ();
  payment ();
  Refusal.note_refused ~scope ~at:(now ()) Credential_rejected;
  ordinary ()
;;

let refused ?retry_after_header ~code body =
  let error = Http_error.HttpError { code; body = Http_error.Received body; retry_after_header } in
  Probe.outcome_of_result ~provider (Error error)
;;

let test_other_replies_send_the_turn () =
  List.iter (fun outcome ->
    payment ();
    let probes = ref 0 and turns = ref 0 in
    let result =
      attempt ~probe:(fun () -> incr probes; outcome)
        (fun () -> incr turns; Ok ())
    in
    check int "one check" 1 !probes;
    check int "turn assembled" 1 !turns;
    check bool "turn result" true (Result.is_ok result))
    [ refused ~code:400 "{}"
    ; refused ~code:403 {|{"error":{"code":"key_limit_exceeded"}}|}
    ; refused ~code:401 "{}"
    ; refused ~code:429 "{}"
    ; Probe.Inconclusive (Agent_core.Error.Internal "fixture timeout")
    ]
;;

let test_first_payment_during_request_check () =
  Refusal.note_refused ~scope ~at:(now ()) Refused_without_reason;
  let result =
    attempt ~probe:(fun () -> refused ~code:402 "{}") (fun () -> Ok ())
  in
  check bool "a first 402 cannot confirm an unexplained refusal" true (Result.is_ok result)
;;

let test_fresh_reset_survives_skip () =
  payment ();
  Refusal.note_refused ~scope ~at:(now ()) Refused_without_reason;
  let probes = ref 0 in
  let probe () = incr probes; refused ~code:402 ~retry_after_header:60. "{}" in
  let result = attempt ~probe (fun () -> fail "turn assembled after repeated refusal") in
  check int "one probe for two prior facts" 1 !probes;
  match result with
  | Error (Agent_core.Error.Api
             (Llm_provider.Retry.PaymentRequired { status = 402; retry_after = Some 60.; _ })) -> ()
  | _ -> fail "the caller needs the new reset"
;;

let test_late_answer_preserves_newer_observation () =
  List.iter (fun (payment_first, request_first) ->
    Window.reset_for_testing ();
    Refusal.note_answered ~scope;
    if payment_first then payment ();
    if request_first then Refusal.note_refused ~scope ~at:(now ()) Refused_without_reason;
    let probe () =
      payment ();
      Refusal.note_refused ~scope ~at:(now ()) Credential_rejected;
      Probe.Answered
    in
    let result = attempt ~probe (fun () -> Ok ()) in
    check bool "turn reached send" true (Result.is_ok result);
    check bool "sibling payment refusal remains" true
      (Option.is_some (Window.observed_payment ~scope ~now:(now ())));
    check bool "sibling credential refusal remains" true
      (Option.map fst (Refusal.refused ~scope) = Some Refusal.Credential_rejected))
    [true, false; false, true; true, true]
;;

(* The rest of the account's earlier refusal is over, so the request is sent
   for the refusal without a reason. Its answer still says the account serves. *)
let test_answer_settles_what_the_account_refused () =
  let refuse at =
    Window.note_observed_exhausted_at ~scope ~source:Window.Provider_quota_refused ~now:at in
  let ended = 10. +. Env_config_keeper.KeeperKeepalive.rate_limit_backoff_cap_sec () in
  List.iter (fun (label, during, left) ->
    Window.reset_for_testing ();
    refuse 10.;
    Refusal.note_refused ~scope ~at:ended Refused_without_reason;
    (* The answer comes two seconds after the request was sent. *)
    let clock = ref ended in
    let probe () = during (); clock := ended +. 2.; Probe.Answered in
    check bool "the turn follows" true
      (Result.is_ok (attempt ~at:(fun () -> !clock) ~probe (fun () -> Ok ())));
    check bool label true ((Window.read ~scope ~now:!clock).Window.unanswered = left))
    [ "an answer settles the earlier refusal", ignore, []
    ; ( "a refusal noted meanwhile stays"
      , (fun () -> refuse (ended +. 1.))
      , [ Window.Refused Window.Provider_quota_refused, ended +. 1. ] )
    ]
;;

let test_wait_stated_by_probe () =
  payment ();
  let probe () = refused ~code:429 ~retry_after_header:60. "{}" in
  match attempt ~probe (fun () -> fail "sent before Retry-After") with
  | Error (Agent_core.Error.Api (Llm_provider.Retry.RateLimited { retry_after = Some 60.; _ })) -> ()
  | _ -> fail "the walk needs the check's Retry-After"
;;

let test_wait_stated_while_checking () =
  let check_wait note reply =
    Window.reset_for_testing ();
    payment ();
    let candidate = candidate () and started = now () in
    let probe () = note candidate started; reply in
    let waiting_error ~release_at =
      check (float 0.001) "original provider deadline" (started +. 60.) release_at;
      Agent_core.Error.Internal "fixture wait"
    in
    match attempt ~candidate ~waiting_error ~probe (fun () -> fail "sent during a wait") with
    | Error (Agent_core.Error.Internal "fixture wait") -> ()
    | _ -> fail "expected the new wait"
  in
  let account _ started =
    Window.note_exhausted ~scope ~source:Payment_refused ~resets_at:(started +. 60.)
  and binding candidate started =
    Runtime_candidate_backpressure.note_rate_limit_at
      ~candidate ~noted_at:started ~retry_after:(Some 60.)
  in
  List.iter (fun note ->
    check_wait note Probe.Answered;
    check_wait note (Probe.Inconclusive (Agent_core.Error.Internal "fixture timeout")))
    [account; binding]
;;

let test_first_refusal_repeat_and_recovery () =
  Eio_main.run @@ fun env ->
  let net = Eio.Stdenv.net env and clock = Eio.Stdenv.clock env in
  Eio_context.set_clock clock;
  Eio.Switch.run @@ fun sw ->
  let respond index _ =
    if index < 2 then `Payment_required, {|{"error":{"message":"no balance"}}|}
    else `OK, Fixture.openai_response (`String "ok")
  in
  let server = Fixture.start_server ~sw ~net ~clock (Fixture.Reply_with respond) in
  let config =
    Llm_provider.Provider_config.make ~kind:OpenAI_compat
      ~model_id:"fixture" ~api_key:"synthetic" ~base_url:server.base_url
      ~system_prompt:"full system" ~cache_session_key:"turn" ()
  in
  let assembled = ref 0 in
  let send () =
    incr assembled;
    let messages = [Llm_provider.Types.user_msg "full history"] in
    Masc.Keeper_provider_subcall.complete ~sw ~net ~clock ~config ~messages ()
    |> Result.map_error (Agent_core.Provider_failure_attribution.core_error_of_http_error ~provider)
  in
  let run () = attempt ~probe:(fun () -> Probe.probe ~sw ~net ~provider config) send in
  let require_402 = function
    | Error (Agent_core.Error.Api
               (Llm_provider.Retry.PaymentRequired { status = 402; retry_after = None; _ })) -> ()
    | _ -> fail "expected undated HTTP 402"
  in
  require_402 (run ());
  check int "first call has no probe" 1 (Fixture.post_count server);
  (* The outer walk records the first refusal for the account. *)
  payment ();
  require_402 (run ());
  check int "repeat sent only the probe" 2 (Fixture.post_count server);
  check int "no second history assembled" 1 !assembled;
  check bool "recovery succeeds immediately" true (Result.is_ok (run ()));
  check int "answer and turn" 4 (Fixture.post_count server);
  check bool "ordinary turn succeeds" true (Result.is_ok (run ()));
  check int "no further check" 5 (Fixture.post_count server);
  check int "exactly three histories assembled" 3 !assembled;
  let open Yojson.Safe.Util in
  let messages request = request |> member "messages" |> to_list in
  let short request =
    let msg = messages request in
    check int "only one message" 1 (List.length msg);
    let item = List.hd msg in
    check string "one user" "user" (member "role" item |> to_string);
    check bool "no history" true (member "content" item <> `String "full history");
    List.iter (fun key -> check bool key true (member key request = `Null))
      ["tools"; "previous_response_id"; "prompt_cache_key"; "session_id"]
  in
  match List.map Yojson.Safe.from_string (Fixture.request_bodies server) with
  | [first; repeat; recovery; resumed; next] ->
    short repeat;
    short recovery;
    List.iter (fun req -> check int "system and user" 2 (List.length (messages req)))
      [first; resumed; next]
  | _ -> fail "unexpected HTTP sequence"
;;

let () =
  run "Keeper payment probe"
    [ "payment",
      [ test_case "an observation clock and a live dispatch clock" `Quick
          (isolated test_observation_and_live_clocks)
      ; test_case "a successful probe preserves the refusal order" `Quick
          (isolated test_probe_preserves_refusal_order)
      ; test_case "no live payment observation" `Quick (isolated test_no_observed_payment)
      ; test_case "other replies allow the turn" `Quick (isolated test_other_replies_send_the_turn)
      ; test_case "first payment refusal during an unrelated check" `Quick
          (isolated test_first_payment_during_request_check)
      ; test_case "new reset survives the skip" `Quick (isolated test_fresh_reset_survives_skip)
      ; test_case "a late answer preserves newer evidence" `Quick
          (isolated test_late_answer_preserves_newer_observation)
      ; test_case "an answer settles what the account refused" `Quick
          (isolated test_answer_settles_what_the_account_refused)
      ; test_case "a probe respects Retry-After" `Quick (isolated test_wait_stated_by_probe)
      ; test_case "a sibling learns a deadline" `Quick (isolated test_wait_stated_while_checking)
      ; test_case "HTTP refusal, repeat and recovery" `Quick
          (isolated test_first_refusal_repeat_and_recovery)
      ] ]
;;
