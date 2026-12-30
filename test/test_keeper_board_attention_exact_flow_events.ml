open Masc
open Test_keeper_board_attention_exact_flow_fixture

module Candidate = Keeper_board_attention_candidate

module Exact_flow = Keeper_board_attention_exact_flow
module Fixture = Exact_output_fixture
module Judgment = Keeper_board_attention_judgment
module Partition = Keeper_board_attention_partition
module Worker = Keeper_board_attention_worker

let new_board_attention_run_full ~before =
  let summary = new_board_attention_run ~before in
  match
    Exact_lane_run_registry.get
      (Exact_lane_run_registry.global ())
      ~run_id:summary.run_id
  with
  | Some run -> run
  | None -> Alcotest.fail "board attention exact run payload was not retained"
;;

(* Direct decision requests use the domain's pool. The full judgment
   opens its own connections. *)
let run_eio_with_http_pool f =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  Masc_http_client.with_scoped_pool ~sw ~env (fun () ->
    f ~sw ~net:(Eio.Stdenv.net env) ~clock:(Eio.Stdenv.clock env))
;;

(* Grant the server to exactly one job. *)
let with_first_pass
      ?(job = Runtime_schema.Board_attention)
      ?(excluded_keepers = [])
      ?(reserves = [])
      ~endpoint
      f
  =
  let server endpoint =
    { Runtime_schema.endpoint; model = "requested-model"; api_key_env = "BOARD_REVIEW_TEST_KEY" }
  in
  Masc_test_deps.with_process_env "BOARD_REVIEW_TEST_KEY" (Some "test-system_one-key") (fun () ->
    Masc_test_deps.with_system_one_policy
      { (Masc_test_deps.shipped_system_one ()) with
        excluded_keepers;
        context_review = Runtime_schema.equal_system_one_job job Context_review;
        routes = [ job, Decision_servers (server endpoint, List.map server reserves) ]
      }
      f)
;;

(* A System One answer to the adapter's relevance question. *)
let first_pass_response
      ?(confidence = 0.6)
      ?probabilities
      ~choice
      ()
  =
  let probabilities = Option.value probabilities ~default:
    (if String.equal choice "relevant" then
       ["relevant", 0.8; "not_relevant", 0.2; "uncertain", 0.]
     else ["relevant", 0.2; "not_relevant", 0.8; "uncertain", 0.]) in
  Yojson.Safe.to_string
    (`Assoc
        [ "model", `String "server-choice"
        ; ( "answers"
          , `Assoc
              [ ( "relevance"
                , `Assoc
                    [ "type", `String "choice"
                    ; "choice", `String choice
                    ; ( "probabilities"
                      , `Assoc
                          (List.map
                             (fun (label, probability) -> label, `Float probability)
                             probabilities) )
                    ; "confidence", `Float confidence
                    ] )
              ] )
        ])
;;

let json_string_field name = function
  | `Assoc fields ->
    (match List.assoc_opt name fields with
     | Some (`String value) -> Some value
     | Some _ | None -> None)
  | _ -> None
;;

let json_field name = function
  | `Assoc fields -> List.assoc_opt name fields
  | _ -> None
;;

let last_log_seq () =
  match Log.Ring.recent ~limit:1 () with
  | (entry : Log.Ring.entry) :: _ -> entry.seq
  | [] -> -1
;;

let check_private_values_absent ~since_seq values =
  let entries = Log.Ring.recent ~limit:1000 ~module_filter:"Keeper" ~since_seq () in
  List.iter (fun value ->
    Alcotest.(check bool) "no private server value in a Keeper message or its details" false
      (List.exists (fun (entry : Log.Ring.entry) ->
         String_util.contains_substring (entry.message ^ Yojson.Safe.to_string entry.details) value)
         entries)) values
;;

let fanout_entry ~since_seq (candidate : Candidate.candidate) =
  Log.Ring.recent ~limit:1000 ~module_filter:"Keeper" ~since_seq ~order:`Oldest_first ()
  |> List.filter_map (fun (entry : Log.Ring.entry) ->
    match json_string_field "post_id" entry.details, json_field "system_one" entry.details with
    | Some post_id, Some receipt when String.equal post_id candidate.signal.post_id ->
      Some (entry.details, receipt)
    | _ -> None)
  |> function
  | [ entry ] -> entry
  | entries -> Alcotest.failf "expected one Board event, found %d" (List.length entries)
;;

let check_visits name receipt expected =
  let open Yojson.Safe.Util in
  let observed =
    member name receipt |> to_list |> List.map (fun visit ->
      let target = member "destination" visit in
      (member "destination_uri" target |> to_string, member "model" target |> to_string),
      (member "reason" visit |> to_string))
  in
  Alcotest.(check (list (pair (pair string string) string))) name expected observed
;;

let check_receipt receipt ~kind ~order ~requested ~endpoint ~model ~body ~passed_over =
  Alcotest.(check (option string)) "route kind" (Some kind) (json_string_field "kind" receipt);
  Alcotest.(check (option string)) "effective order" order (json_string_field "order" receipt);
  Alcotest.(check (option string)) "requested model" (Some requested)
    (json_string_field "requested_model" receipt);
  let provenance = Yojson.Safe.Util.member "provenance" receipt in
  Alcotest.(check bool) "only a confirmed model is named" true
    (json_field "model" provenance = Some model);
  List.iter (fun (name, expected) ->
    Alcotest.(check (option string)) name (Some expected) (json_string_field name provenance))
    [ "endpoint", endpoint; "request_body_sha256", Agent_core_sha256.hex body ];
  check_visits "passed_over" receipt passed_over
;;

(* The [system_one] details of every terminal entry the flow logged for this
   candidate after [since_seq]. *)
let terminal_first_pass_entries ~since_seq ~candidate_id =
  Log.Ring.recent ~limit:1000 ~module_filter:"Keeper" ~since_seq ~order:`Oldest_first ()
  |> List.filter_map (fun (entry : Log.Ring.entry) ->
    match entry.details with
    | `Assoc fields ->
      (match List.assoc_opt "candidate_id" fields, List.assoc_opt "system_one" fields with
       | Some (`String id), Some first_pass when String.equal id candidate_id -> Some first_pass
       | _ -> None)
    | _ -> None)
;;

type first_pass_run =
  { result : (Candidate.judgment, string Exact_flow.execution_error) result
  ; first_pass_posts : int
  ; first_pass_destination : string
  ; first_pass_request_bodies : string list
  ; llm_posts : int
  ; terminal_first_pass : Yojson.Safe.t list
  ; exact_selected_slot : string option
  ; exact_input : Yojson.Safe.t
  ; exact_output : Yojson.Safe.t
  }

(* Run the exact flow with System One in front of one independently answering slot. *)
let execute_behind_first_pass
      ?job
      ?(first_pass_confidence = 0.6)
      ?first_pass_probabilities
      ?(make_candidate = candidate)
      ?(answer = judgment_output)
      ~name
      ~first_pass_choice
      ()
  =
  with_prompt_registry (fun () ->
    run_eio_with_http_pool (fun ~sw ~net ~clock ->
      let candidate = make_candidate name in
      let first_pass =
        Fixture.start_server
          ~sw
          ~net
          ~clock
          (Fixture.Reply
             (first_pass_response
                ~confidence:first_pass_confidence
                ?probabilities:first_pass_probabilities
                ~choice:first_pass_choice
                ()))
      in
      let llm =
        Fixture.start_server
          ~sw
          ~net
          ~clock
          (Fixture.Reply
             (Fixture.openai_response
                (answer ~candidate_id:candidate.candidate_id)))
      in
      publish_lane [ target (name ^ "-llm") llm.base_url ];
      let prepared =
        match prepare_exact ~net:(Some net) candidate with
        | Ok prepared -> prepared
        | Error _ -> Alcotest.fail "the System One fixture candidate was not admitted"
      in
      with_first_pass ?job ~endpoint:first_pass.base_url (fun () ->
        let since_seq = last_log_seq () in
        let before = board_attention_run_ids () in
        let result =
          Exact_flow.execute
            ~clock
            ~callback_error_to_string:Fun.id
            ~before_visit:(fun _ -> Ok ())
            ~on_advance:(fun ~left:_ ~next:_ -> Ok ())
            prepared
        in
        let run = new_board_attention_run_full ~before in
        let Exact_lane_run_registry.Exact_input exact_input = run.input in
        let exact_selected_slot, exact_output =
          match run.status with
          | Exact_lane_run_registry.Completed
              { outcome = Exact_lane_run_registry.Succeeded
              ; selected_slot
              ; output
              ; _
              } ->
            selected_slot, output
          | Exact_lane_run_registry.Running
          | Exact_lane_run_registry.Completed _
          | Exact_lane_run_registry.Completion_persistence_failed _ ->
            Alcotest.fail "System One fixture did not close the exact run as succeeded"
        in
        { result
        ; first_pass_posts = Fixture.post_count first_pass
        ; first_pass_destination = first_pass.base_url
        ; first_pass_request_bodies = Fixture.request_bodies first_pass
        ; llm_posts = Fixture.post_count llm
        ; terminal_first_pass =
            terminal_first_pass_entries ~since_seq ~candidate_id:candidate.candidate_id
        ; exact_selected_slot
        ; exact_input
        ; exact_output
        })))
;;

let check_terminal_first_pass label ~answer ~rejudged run =
  match run.terminal_first_pass with
  | [ first_pass ] ->
    Alcotest.(check (option string))
      (label ^ ": the decision server's answer on the terminal entry")
      (Some answer)
      (json_string_field "answer" first_pass);
    Alcotest.(check (option string))
      (label ^ ": what the LLM lane decided after System One")
      rejudged
      (json_string_field "rejudged" first_pass)
  | entries ->
    Alcotest.failf
      "%s: expected one terminal entry for the candidate, found %d"
      label
      (List.length entries)
;;

let expected_first_pass_provenance run : Candidate.system_one_provenance =
  match run.first_pass_request_bodies with
  | [ body ] ->
    { destination_uri = run.first_pass_destination
    ; answering_model_id = "server-choice"
    ; request_body_sha256 = Agent_core_sha256.hex body
    }
  | bodies ->
    Alcotest.failf
      "expected one exact System One request body, saw %d"
      (List.length bodies)
;;

let check_terminal_provenance label run (provenance : Candidate.system_one_provenance) =
  match run.terminal_first_pass with
  | [ first_pass ] ->
    let recorded = Yojson.Safe.Util.member "provenance" first_pass in
    Alcotest.(check (option string)) (label ^ ": destination")
      (Some provenance.destination_uri) (json_string_field "endpoint" recorded);
    Alcotest.(check (option string)) (label ^ ": request digest")
      (Some provenance.request_body_sha256) (json_string_field "request_body_sha256" recorded);
    Alcotest.(check (option string)) (label ^ ": submitted model")
      (Some "requested-model") (json_string_field "requested_model" first_pass);
    Alcotest.(check bool) (label ^ ": a different server-reported model stays private") true
      (json_field "model" recorded = Some `Null)
  | _ -> Alcotest.failf "%s: terminal evidence is missing" label
;;

let check_terminal_confidence label run expected =
  match run.terminal_first_pass with
  | [ first_pass ] ->
    (match json_field "confidence" first_pass with
     | Some (`Float confidence) ->
       Alcotest.(check (float 0.000001))
         (label ^ ": the terminal entry keeps the decision server's confidence")
         expected
         confidence
     | Some _ | None -> Alcotest.failf "%s: terminal entry has no numeric confidence" label)
  | _ -> Alcotest.failf "%s: terminal evidence is missing" label
;;

let test_first_pass_relevant_is_kept () =
  let run =
    execute_behind_first_pass
      ~name:"board-attention-first-relevant"
      ~first_pass_choice:"relevant"
      ~first_pass_confidence:0.9
      ~first_pass_probabilities:[ "relevant", 0.95; "not_relevant", 0.05; "uncertain", 0. ]
      ()
  in
  check_terminal_first_pass "relevant" ~answer:"relevant" ~rejudged:None run;
  check_terminal_confidence "relevant" run 0.9;
  match run.result with
  | Ok judgment ->
    Alcotest.(check int) "decision server asked once" 1 run.first_pass_posts;
    Alcotest.(check int) "the LLM lane is not asked" 0 run.llm_posts;
    Alcotest.(check (option string))
      "a direct decision uses no full judgment slot"
      None
      run.exact_selected_slot;
    Alcotest.(check bool)
      "the exact-run output keeps the accepted judgment"
      true
      (run.exact_output = Candidate.judgment_to_yojson judgment);
    (match judgment.Candidate.source with
     | Candidate.Vendor_system_one provenance ->
       let expected = expected_first_pass_provenance run in
       Alcotest.(check string)
         "the configured destination is durable"
         run.first_pass_destination
         provenance.destination_uri;
       Alcotest.(check string)
         "the model named in the decision response"
         "server-choice"
         provenance.answering_model_id;
       Alcotest.(check string)
         "the exact request bytes are durable"
         expected.request_body_sha256
         provenance.request_body_sha256;
       check_terminal_provenance "relevant" run provenance
     | Candidate.Exact_attempt _ | Candidate.Cli_lane_slot ->
       Alcotest.fail "a relevant decision must identify the answering server")
  | Error _ -> Alcotest.fail "a relevant first answer did not complete the flow"
;;

let check_judged_by_the_llm_lane ?(first_requests = 1) label run =
  match run.result with
  | Ok judgment ->
    Alcotest.(check int) (label ^ ": calls to the decision server") first_requests run.first_pass_posts;
    Alcotest.(check int) (label ^ ": the LLM lane judges it") 1 run.llm_posts;
    (match judgment.Candidate.source with
     | Candidate.Exact_attempt _ -> ()
     | Candidate.Vendor_system_one _ | Candidate.Cli_lane_slot ->
       Alcotest.failf "%s: the judgment must come from the LLM lane" label);
    (match judgment.Candidate.verdict.Judgment.decision with
     | Judgment.Relevant -> ()
     | Judgment.Not_relevant ->
       Alcotest.failf "%s: the LLM lane's relevant verdict was not the one kept" label)
  | Error _ -> Alcotest.failf "%s: the LLM lane did not complete the flow" label
;;

let test_board_without_a_route_uses_only_full_judgment () =
  let run =
    execute_behind_first_pass ~job:Context_review ~name:"board-without-route"
      ~first_pass_choice:"not_relevant" ~first_pass_confidence:1. ()
  in
  check_judged_by_the_llm_lane ~first_requests:0 "only context review has a server" run;
  check_terminal_first_pass "unconfigured" ~answer:"off" ~rejudged:None run;
  Alcotest.(check (list (option string))) "the gate explains why there was no first request"
    [ Some "route_unconfigured" ] (List.map (json_string_field "reason") run.terminal_first_pass)
;;

let discovery_comment_with_parent ~parent_id name =
  let c = candidate name in
  let comment_id =
    match Board.Comment_id.of_string "c-1234567890abcdef1234567890abcdef" with
    | Ok id -> id
    | Error e -> Alcotest.fail (Board.show_board_error e)
  in
  let signal =
    { c.signal with
      kind = Board_dispatch.Board_comment_added { comment_id; parent_id }
    ; title = "A different service's release"
    ; content = "The team will check its runtime before the next release."
    }
  in
  { c with signal; audience = Board.Thread_participants
  ; candidate_id = Candidate.candidate_id_of_signal ~keeper_name:c.keeper_name signal }
;;

let unrelated_comment_output ~candidate_id =
  `Assoc ["verdicts", `List [`Assoc
    [ "candidate_id", `String candidate_id
    ; "decision", `String "not_relevant"
    ; "rationale", `String "Another team is checking its own runtime." ]]]
;;

let discovery_comment = discovery_comment_with_parent ~parent_id:None

let other_parent =
  match Board.Comment_id.of_string "c-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" with
  | Ok id -> id
  | Error e -> Alcotest.fail (Board.show_board_error e)
;;

let thread_reply = discovery_comment_with_parent ~parent_id:(Some other_parent)

let first_pass_signal bodies =
  match bodies with
  | [body] -> Yojson.Safe.Util.(Yojson.Safe.from_string body |> member "state" |> member "signal")
  | _ -> Alcotest.fail "missing or ambiguous Board judgment request"
;;

let check_other_reply signal =
  Alcotest.(check (option string)) "the actual parent id reaches the judge"
    (Some (Board.Comment_id.to_string other_parent)) (json_string_field "parent_id" signal);
  Alcotest.(check bool) "direct delivery already accounted for the parent author" true
    (json_field "reply_to_other_author" signal = Some (`Bool true))
;;

let full_review_signal candidate =
  match Candidate.singleton_judgment_request candidate with
  | Error detail -> Alcotest.fail detail
  | Ok request ->
    (match Yojson.Safe.Util.member "items" request with
     | `List [item] -> Yojson.Safe.Util.member "signal" item
     | _ -> Alcotest.fail "expected the candidate being judged")
;;

let test_comment_requires_a_confirmed_positive () =
  let reply = thread_reply "board-comment-review" in
  check_other_reply (full_review_signal reply);
  let different_route = { reply with audience = Board.Discoverable } in
  Alcotest.(check bool) "a parent id alone cannot establish that the reply was for someone else"
    true (json_field "reply_to_other_author" (full_review_signal different_route) = None);
  let reviewed =
    execute_behind_first_pass ~name:"board-comment-review" ~make_candidate:thread_reply
      ~first_pass_choice:"relevant" ~first_pass_confidence:0.35
      ~first_pass_probabilities:["relevant", 0.57; "not_relevant", 0.41; "uncertain", 0.02]
      ~answer:unrelated_comment_output ()
  in
  check_terminal_first_pass "discovery" ~answer:"comment_review" ~rejudged:(Some "not_relevant") reviewed;
  check_terminal_provenance "discovery" reviewed (expected_first_pass_provenance reviewed);
  check_other_reply (first_pass_signal reviewed.first_pass_request_bodies);
  check_other_reply (Yojson.Safe.Util.member "signal" reviewed.exact_input);
  (match reviewed.result with
   | Ok ({ Candidate.verdict = { decision = Judgment.Not_relevant; _ }
         ; source = Candidate.Exact_attempt _; _ } as result) ->
     Alcotest.(check bool) "only the full verdict becomes the durable judgment" true
       (reviewed.exact_output = Candidate.judgment_to_yojson result)
   | Ok _ | Error _ -> Alcotest.fail "a tentative comment would have woken its reader");
  let confirmed =
    execute_behind_first_pass ~name:"board-comment-confirm" ~make_candidate:thread_reply
      ~first_pass_choice:"relevant" ~first_pass_confidence:1.
      ~first_pass_probabilities:["relevant", 1.; "not_relevant", 0.; "uncertain", 0.] ()
  in
  check_judged_by_the_llm_lane "confirmed discovery" confirmed;
  check_other_reply (Yojson.Safe.Util.member "signal" confirmed.exact_input);
  check_terminal_first_pass "confirmed discovery" ~answer:"comment_review" ~rejudged:(Some "relevant") confirmed;
  let negative =
    execute_behind_first_pass ~name:"board-comment-negative" ~make_candidate:discovery_comment
      ~first_pass_choice:"not_relevant" ~first_pass_confidence:1.
      ~first_pass_probabilities:["relevant", 0.; "not_relevant", 1.; "uncertain", 0.] ()
  in
  Alcotest.(check int) "unrelated comments take no full slot" 0 negative.llm_posts;
  Alcotest.(check bool) "a top-level comment is not a reply to another comment" true
    (json_field "reply_to_other_author" (first_pass_signal negative.first_pass_request_bodies) = None);
  check_terminal_first_pass "unrelated comment" ~answer:"not_relevant" ~rejudged:None negative
;;

let test_first_pass_confident_not_relevant_is_kept () =
  let run =
    execute_behind_first_pass
      ~name:"board-attention-first-not-relevant"
      ~first_pass_choice:"not_relevant"
      ~first_pass_confidence:0.9
      ~first_pass_probabilities:[ "relevant", 0.05; "not_relevant", 0.95; "uncertain", 0. ]
      ()
  in
  check_terminal_first_pass "not_relevant" ~answer:"not_relevant" ~rejudged:None run;
  check_terminal_confidence "not_relevant" run 0.9;
  match run.result with
  | Ok judgment ->
    Alcotest.(check int) "decision server asked once" 1 run.first_pass_posts;
    Alcotest.(check int) "the LLM lane is not asked" 0 run.llm_posts;
    (match judgment.Candidate.verdict.Judgment.decision with
     | Judgment.Not_relevant -> ()
     | Judgment.Relevant -> Alcotest.fail "the negative first decision should settle the candidate");
    (match judgment.Candidate.source with
     | Candidate.Vendor_system_one provenance ->
       Alcotest.(check string)
         "the exact request bytes are durable"
         (expected_first_pass_provenance run).request_body_sha256
         provenance.request_body_sha256;
       check_terminal_provenance "not_relevant" run provenance
     | Candidate.Exact_attempt _ | Candidate.Cli_lane_slot ->
       Alcotest.fail "a settled negative decision must identify the answering server")
  | Error _ -> Alcotest.fail "a confident not-relevant first answer did not complete the flow"
;;

let settle_floor =
  (Masc_test_deps.shipped_system_one ()).Runtime_schema.board_attention_confidence_floor
;;

let below_the_settle_floor = settle_floor /. 2.0

(* Either decision below the floor goes to the LLM lane, and the terminal entry
   keeps what the first pass decided next to what the lane decided. *)
let test_first_pass_low_confidence_is_judged_again () =
  List.iter
    (fun choice ->
       let run =
         execute_behind_first_pass
           ~name:("board-attention-first-low-confidence-" ^ choice)
           ~first_pass_choice:choice
           ~first_pass_confidence:below_the_settle_floor
           ()
       in
       let label = "low-confidence " ^ choice in
       check_judged_by_the_llm_lane label run;
       check_terminal_first_pass label ~answer:"low_confidence" ~rejudged:(Some "relevant") run;
       check_terminal_provenance label run (expected_first_pass_provenance run);
       check_terminal_confidence label run below_the_settle_floor;
       match run.terminal_first_pass with
       | [ first_pass ] ->
         Alcotest.(check (option string))
           (label ^ ": the terminal entry keeps the first decision")
           (Some choice)
           (json_string_field "decision" first_pass)
       | _ -> Alcotest.failf "%s: terminal evidence is missing" label)
    [ "relevant"; "not_relevant" ]
;;

(* An explicit uncertain answer delegates to the full judgment lane. *)
let test_first_pass_uncertain_is_judged_again () =
  let run =
    execute_behind_first_pass
      ~name:"board-attention-first-uncertain"
      ~first_pass_choice:"uncertain"
      ~first_pass_confidence:0.26
      ~first_pass_probabilities:[ "relevant", 0.2; "not_relevant", 0.2; "uncertain", 0.6 ]
      ()
  in
  check_judged_by_the_llm_lane "uncertain" run;
  check_terminal_first_pass "uncertain" ~answer:"uncertain" ~rejudged:(Some "relevant") run;
  check_terminal_provenance "uncertain" run (expected_first_pass_provenance run);
  check_terminal_confidence "uncertain" run 0.26
;;

let test_first_pass_confidence_at_the_floor_settles () =
  let run =
    execute_behind_first_pass
      ~name:"board-attention-first-at-the-floor"
      ~first_pass_choice:"not_relevant"
      ~first_pass_confidence:settle_floor
      ()
  in
  Alcotest.(check int) "the LLM lane is not asked at the floor" 0 run.llm_posts;
  check_terminal_first_pass "at the floor" ~answer:"not_relevant" ~rejudged:None run
;;

let test_first_pass_invalid_confidence_is_judged_again () =
  List.iter (fun confidence ->
    let run = execute_behind_first_pass ~name:"board-attention-first-invalid-confidence"
        ~first_pass_choice:"relevant" ~first_pass_confidence:confidence () in
    check_judged_by_the_llm_lane "invalid confidence" run;
    check_terminal_first_pass "invalid confidence" ~answer:"failed" ~rejudged:None run;
    match run.terminal_first_pass with
    | [ entry ] -> check_visits "attempts" entry
        [ (run.first_pass_destination, "requested-model"), "response_unusable" ]
    | _ -> Alcotest.fail "no evidence of the unusable answer")
    [-0.1; 1.5]
;;

let test_first_pass_low_confidence_cli_fallback_is_in_the_terminal_entry () =
  Fixture.with_official_client_runtimes (fun () ->
  with_prompt_registry (fun () ->
    run_eio_with_http_pool (fun ~sw ~net ~clock ->
      let candidate = candidate "board-attention-first-cli-fallback" in
      let first_pass =
        Fixture.start_server
          ~sw
          ~net
          ~clock
          (Fixture.Reply
             (first_pass_response ~confidence:below_the_settle_floor ~choice:"not_relevant" ()))
      in
      publish_lane
        ~official_clients:[ Fixture.cli_primary_runtime ]
        [ target "board-attention-first-closed-http" "http://127.0.0.1:1" ];
      let prepared =
        match prepare_exact ~net:(Some net) candidate with
        | Ok prepared -> prepared
        | Error _ -> Alcotest.fail "the first-pass CLI fallback fixture did not prepare"
      in
      let before = board_attention_run_ids () in
      let cli_calls = ref 0 in
      let result, terminal_first_pass =
        with_first_pass ~endpoint:first_pass.base_url (fun () ->
          let since_seq = last_log_seq () in
          let result =
            Exact_flow.execute
              ~cli_runner:(cli_success_runner candidate cli_calls)
              ~clock
              ~callback_error_to_string:Fun.id
              ~before_visit:(fun _ -> Ok ())
              ~on_advance:(fun ~left:_ ~next:_ -> Ok ())
              prepared
          in
          ( result
          , terminal_first_pass_entries
              ~since_seq
              ~candidate_id:candidate.Candidate.candidate_id ))
      in
      (match result with
       | Ok judgment ->
         Alcotest.(check string)
           "the declared CLI slot supplies the final judgment"
           Fixture.cli_primary_runtime
           judgment.Candidate.slot_id;
         (match judgment.Candidate.source with
          | Candidate.Cli_lane_slot -> ()
          | Candidate.Exact_attempt _ | Candidate.Vendor_system_one _ ->
            Alcotest.fail "the CLI fallback judgment lost its source")
       | Error _ -> Alcotest.fail "the declared CLI fallback did not answer");
      Alcotest.(check int) "The decision server is asked once" 1 (Fixture.post_count first_pass);
      Alcotest.(check int) "the CLI fallback is asked once" 1 !cli_calls;
      (match terminal_first_pass with
       | [ first_pass ] ->
         Alcotest.(check (option string))
           "the terminal entry keeps the decision server's answer"
           (Some "low_confidence")
           (json_string_field "answer" first_pass);
         Alcotest.(check (option string))
           "the terminal entry includes the CLI fallback decision"
           (Some "relevant")
           (json_string_field "rejudged" first_pass)
       | entries ->
         Alcotest.failf
           "expected one terminal System One entry after the CLI fallback, found %d"
           (List.length entries));
      check_cli_run_selected ~before ~slot_id:Fixture.cli_primary_runtime)))
;;

let test_first_pass_choice_outside_the_question_is_judged_again () =
  let since_seq = last_log_seq () in
  let private_label = "unoffered-private-label" in
  let run = execute_behind_first_pass ~name:"board-attention-first-unknown-choice"
      ~first_pass_choice:private_label () in
  check_judged_by_the_llm_lane "unknown choice" run;
  check_terminal_first_pass "unknown choice" ~answer:"failed" ~rejudged:None run;
  check_terminal_provenance "unknown choice" run (expected_first_pass_provenance run);
  Alcotest.(check (list (option string))) "a fixed failure reason" [Some "invalid_choice"]
    (List.map (json_string_field "reason") run.terminal_first_pass);
  check_private_values_absent ~since_seq [ private_label; "server-choice" ]
;;

(* The adapter alone, against the same stand-in: the request offers the two
   decisions under their labels, and a not-relevant answer decodes to
   [Not_relevant] rather than an error. *)
let with_board_admission_workspace f =
  with_temp_base "board-normal-admission" (fun base_path ->
    let config = Workspace.default_config base_path in
    Fun.protect ~finally:(fun () ->
      Keeper_registry.For_testing.clear ();
      Board_dispatch.reset_for_test ();
      Board.reset_global_for_test ()) (fun () ->
      ignore (Workspace.init config ~agent_name:None : string);
      Board_dispatch.reset_for_test ();
      Board.reset_global_for_test ();
      Result.get_ok (Board_dispatch.init_jsonl ~base_path
        ~recipient_lookup:Recipient_lookup.none_declared ());
      f config))
;;

let admission_meta ?(paused = false) config name =
  let meta = Masc_test_deps.meta_of_json_fixture
      (`Assoc ["name", `String name; "trace_id", `String ("trace-" ^ name)])
    |> Result.get_ok in
  let meta = { meta with Keeper_meta_contract.paused } in
  let dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path:config.Workspace.base_path in
  Fs_compat.mkdir_p dir;
  Out_channel.with_open_text (Filename.concat dir (name ^ ".toml")) (fun oc ->
    output_string oc "[keeper]\ninstructions = \"Review Board evidence.\"\nsandbox_profile = \"docker\"\nsandbox_image = \"base\"\nboard_interests = [\"research\"]\n");
  Keeper_meta_store.replace_snapshot config meta |> Result.get_ok;
  let resolved = Keeper_meta_store.read_effective_meta config name |> Result.get_ok |> Option.get in
  ignore (Keeper_registry.For_testing.register ~base_path:config.base_path name resolved);
  resolved
;;

let admission_post ~author ~title =
  match Board_dispatch.create_post ~author ~title ~content:"new research evidence"
      ~post_kind:Board.Human_post ~visibility:Board.Internal () with
  | Ok post -> post
  | Error error -> Alcotest.fail (Board.Post_publication_failure.to_string error)
;;

let admission_candidate config meta signal =
  let id = Candidate.candidate_id_of_signal ~keeper_name:meta.Keeper_meta_contract.name signal in
  match Candidate.load_candidates ~base_path:config.Workspace.base_path ~keeper_name:meta.name with
  | Error detail -> Alcotest.fail detail
  | Ok candidates ->
      match List.find_opt (fun c -> String.equal c.Candidate.candidate_id id) candidates with
      | Some candidate -> candidate
      | None -> Alcotest.fail "normal producer candidate missing"
;;

let test_normal_discoverable_producer_batches_owner_cursor_catchup () =
  run_eio_with_http_pool (fun ~sw ~net ~clock ->
    with_board_admission_workspace (fun config ->
      let first = admission_meta config "normal-first" in
      let second = admission_meta config "normal-second" in
      let paused_initial = admission_meta ~paused:true config "paused-initial" in
      let paused_established = admission_meta ~paused:true config "paused-established" in
      let judged_meta = admission_meta config "prior-judgment" in
      ignore (admission_post ~author:"baseline-author" ~title:"baseline");
      List.iter (fun meta -> ignore (Keeper_world_observation.collect_board_events
        ~base_path:config.base_path ~meta)) [first; second; paused_established; judged_meta];
      let previous_cursor = (Option.get (Keeper_registry.get ~base_path:config.base_path paused_established.name)).board_cursor_ts in
      let request_signal = ref None in
      let release, resolver = Eio.Promise.create () in
      let answer _ body =
        let questions = Yojson.Safe.Util.(Yojson.Safe.from_string body |> member "questions" |> to_assoc) in
        let answers = List.map (fun (id, _) -> id, `Assoc
          ["type", `String "choice"; "choice", `String "not_relevant";
           "confidence", `Float 1.; "probabilities", `Assoc
             ["relevant", `Float 0.; "not_relevant", `Float 1.; "uncertain", `Float 0.]]) questions in
        `OK, Yojson.Safe.to_string (`Assoc ["model", `String "server-choice"; "answers", `Assoc answers]) in
      let first_pass = Fixture.start_server ~sw ~net ~clock
          ~on_request_before_reply:(fun () -> Eio.Promise.await release)
          (Fixture.Reply_with answer) in
      with_first_pass ~endpoint:first_pass.base_url (fun () ->
        Eio.Switch.run (fun batch_sw ->
          Board_dispatch.set_board_signal_hook (fun addressed ->
            let signal = addressed.Board_dispatch.signal in
            request_signal := Some signal;
            (* A recovered prior judgment with a Ready root must stay with
               ordinary delivery; stable-id duplicates are not fresh work. *)
            let candidate = Candidate.of_board_signal ~meta:judged_meta ~author:Candidate.Human_author ~recorded_at:1. addressed in
            ignore (Candidate.record ~base_path:config.base_path candidate);
            let judgment : Candidate.judgment =
              { verdict = { Judgment.decision = Judgment.Not_relevant; rationale = "already judged" }
              ; slot_id = "prior-cli"; source = Candidate.Cli_lane_slot; judged_at = 2. } in
            ignore (Candidate.record_judgment ~base_path:config.base_path candidate judgment |> Result.get_ok);
            ignore (Partition.ensure_roots ~base_path:config.base_path ~keeper_name:judged_meta.name [candidate] |> Result.get_ok);
            let deliver () = Keeper_keepalive_signal.wakeup_relevant_keeper_for_board_signal ~config
              ~dispatch_discoverable_post:(Keeper_board_attention_fanout.enqueue_discoverable_post ~sw:batch_sw ~clock ~config)
              addressed in
            deliver ();
            deliver ());
          Fun.protect ~finally:(fun () -> ignore (Eio.Promise.try_resolve resolver ())) (fun () ->
            ignore (admission_post ~author:"external-author" ~title:"normal research");
            let signal = Option.get !request_signal in
            (* Established fleet I/O must not run on the receipt fiber. *)
            let id = Candidate.candidate_id_of_signal ~keeper_name:first.name signal in
            Alcotest.(check bool) "reserved before asynchronous admission" true
              (Keeper_board_attention_admission.blocked ~base_path:config.base_path ~candidate_id:id);
            Eio.Promise.await first_pass.first_request_arrived;
            List.iter (fun meta ->
              (match (admission_candidate config meta signal).status with
               | Candidate.Pending _ -> ()
               | _ -> Alcotest.fail "vendor was called before durable pending evidence");
              let caught_up = Keeper_world_observation.collect_board_events ~base_path:config.base_path ~meta in
              Alcotest.(check int) "owner independently acknowledges one new post" 1 caught_up.posts_after_cursor;
              let repeated = Keeper_world_observation.collect_board_events ~base_path:config.base_path ~meta in
              Alcotest.(check int) "owner catchup is idempotent" 0 repeated.posts_after_cursor) [first; second];
            (match (admission_candidate config paused_initial signal).status with
             | Candidate.Pending _ -> () | _ -> Alcotest.fail "paused first cursor lost fallback");
            (match (admission_candidate config judged_meta signal).status with
             | Candidate.Judged _ -> () | _ -> Alcotest.fail "prior judgment was replaced");
            Alcotest.(check (float 0.)) "paused established cursor stays unadvanced" previous_cursor
              (Option.get (Keeper_registry.get ~base_path:config.base_path paused_established.name)).board_cursor_ts));
        let signal = Option.get !request_signal in
        List.iter (fun meta ->
          (match (admission_candidate config meta signal).status with
           | Candidate.Consumed { resolution = Candidate.Judged_and_delivered { delivery = Candidate.Not_relevant; _ }; _ } -> ()
           | _ -> Alcotest.fail "normal batch did not settle");
          Alcotest.(check bool) "lease released after batch" false
            (Keeper_board_attention_admission.blocked ~base_path:config.base_path
               ~candidate_id:(Candidate.candidate_id_of_signal ~keeper_name:meta.name signal))) [first; second];
        let resumed = { paused_established with Keeper_meta_contract.paused = false } in
        Keeper_meta_store.replace_snapshot config resumed |> Result.get_ok;
        ignore (Keeper_world_observation.collect_board_events ~base_path:config.base_path ~meta:resumed);
        ignore (admission_candidate config resumed signal);
        match Fixture.request_bodies first_pass with
        | [body] ->
            let questions = Yojson.Safe.Util.(Yojson.Safe.from_string body |> member "questions" |> to_assoc) in
            Alcotest.(check int) "one normal request serves two owners" 2 (List.length questions);
            List.iter (fun meta -> Alcotest.(check bool) "owner question present" true
              (List.mem_assoc (Candidate.candidate_id_of_signal ~keeper_name:meta.Keeper_meta_contract.name signal) questions)) [first; second]
        | _ -> Alcotest.fail "normal producer split or retried vendor requests")))
;;

let test_off_switch_releases_discoverable_admission () =
  run_eio (fun ~sw:_ ~net:_ ~clock ->
    with_board_admission_workspace (fun config ->
      let meta = admission_meta config "off-switch-owner" in
      let finished = Eio.Switch.run (fun sw -> sw) in
      let signal = signal "off-switch-event" in
      (try Keeper_board_attention_fanout.enqueue_discoverable_post ~sw:finished ~clock ~config signal
       with Invalid_argument _ -> ());
      let id = Candidate.candidate_id_of_signal ~keeper_name:meta.name signal in
      Alcotest.(check bool) "finished switch cannot strand ownership" false
        (Keeper_board_attention_admission.blocked ~base_path:config.base_path ~candidate_id:id);
      (* A cancelled-but-not-released switch must refuse immediately, without
         waiting for unrelated switch fibers to join. *)
      (try Eio.Switch.run (fun sw ->
        Eio.Switch.fail sw Exit;
        Eio.Cancel.protect (fun () ->
          (try Keeper_board_attention_fanout.enqueue_discoverable_post ~sw ~clock ~config signal
           with Eio.Cancel.Cancelled _ -> ());
          Alcotest.(check bool) "off switch refuses before teardown" false
            (Keeper_board_attention_admission.blocked ~base_path:config.base_path ~candidate_id:id)))
       with Exit -> ());
      Alcotest.(check bool) "cancelled switch releases the skipped child" false
        (Keeper_board_attention_admission.blocked ~base_path:config.base_path ~candidate_id:id)))
;;

let test_admission_uses_canonical_workspace_scope () =
  with_temp_base "board-admission-alias" (fun base_path ->
    with_temp_base "board-admission-other" (fun other ->
      let token = Keeper_board_attention_admission.reserve_batch ~base_path ~candidate_ids:["same-event"] in
      Fun.protect ~finally:(fun () -> Keeper_board_attention_admission.release token) (fun () ->
        Alcotest.(check bool) "workspace alias shares admission" true
          (Keeper_board_attention_admission.blocked ~base_path:(Filename.concat base_path ".") ~candidate_id:"same-event");
        Alcotest.(check bool) "other workspace is independent" false
          (Keeper_board_attention_admission.blocked ~base_path:other ~candidate_id:"same-event"))))
;;

let test_worker_rechecks_admission_after_prepare () =
  run_eio (fun ~sw:_ ~net:_ ~clock:_ ->
    with_temp_base "board-worker-admission-race" (fun base_path ->
      let candidate = candidate "prepare-admission-race" in
      ignore (Candidate.record ~base_path candidate);
      ignore (Partition.ensure_roots ~base_path ~keeper_name:candidate.keeper_name [candidate] |> Result.get_ok);
      let token = ref None in
      Fun.protect ~finally:(fun () -> Option.iter Keeper_board_attention_admission.release !token) (fun () ->
        let result = Worker.For_testing.process_next_with_claim_ready_exact
          ~now:(fun () -> 3.) ~worker_epoch:(Partition.Worker_epoch.generate ()) ~base_path
          ~keeper_name:candidate.keeper_name
          ~prepare:(fun _ ->
            token := Some (Keeper_board_attention_admission.reserve_batch ~base_path ~candidate_ids:[candidate.candidate_id]); Ok ())
          ~claim_ready_exact:(fun ~now:_ ~worker_epoch:_ ~base_path:_ ~keeper_name:_ ~partition_id:_ ~generation:_ ->
            Alcotest.fail "singleton claim bypassed newly acquired batch lease")
          ~execute:(fun ~before_visit:_ ~on_advance:_ () -> Alcotest.fail "singleton execution bypassed batch lease") in
        match result with
        | Ok (Worker.Rescan_later _) -> ()
        | _ -> Alcotest.fail "prepare-to-claim race did not preserve batch ownership")))
;;

let wait_until ~clock what condition =
  let rec poll () =
    if not (condition ())
    then (
      Eio.Time.sleep clock 0.01;
      poll ())
  in
  match Eio.Time.with_timeout clock 30.0 (fun () -> poll (); Ok ()) with
  | Ok () -> ()
  | Error `Timeout -> Alcotest.failf "timed out waiting for %s" what
;;

(* The whole worker runs, with no network, so each drain ends at preparation
   and leaves its root [Ready]. The second root can only come from a drain
   that ran after the reported ledger error. *)
let test_worker_outlives_a_ledger_error_before_a_claim () =
  run_eio (fun ~sw:_ ~net:_ ~clock ->
    with_temp_base "board-worker-ledger-error" (fun base_path ->
      let first = candidate "ledger-error-first" in
      let second = candidate "ledger-error-second" in
      let keeper_name = first.keeper_name in
      let record candidate =
        match Candidate.record ~base_path candidate with
        | Candidate.Recorded _ -> ()
        | Candidate.Duplicate _ -> Alcotest.fail "fresh candidate duplicated"
        | Candidate.Record_error detail -> Alcotest.fail detail
      in
      let roots () =
        match Partition.load ~base_path ~keeper_name with
        | Ok roots -> List.length roots
        | Error detail -> Alcotest.fail detail
      in
      let pre_claim_prefix =
        Worker.For_testing.drain_error_to_string
          (Worker.For_testing.Pre_claim_ledger_failed "")
      in
      let error_reported () =
        match Keeper_registry.get ~base_path keeper_name with
        | Some { Keeper_registry.last_error = Some detail; _ } ->
          String.starts_with ~prefix:pre_claim_prefix detail
        | Some { Keeper_registry.last_error = None; _ } -> false
        | None -> Alcotest.fail "the Keeper is not registered"
      in
      let wake () =
        match Keeper_board_attention_worker_wake.request ~base_path ~keeper_name with
        | Ok
            ( Keeper_board_attention_worker_wake.Signaled
            | Keeper_board_attention_worker_wake.Coalesced ) -> ()
        | Ok Keeper_board_attention_worker_wake.Not_registered ->
          Alcotest.fail "the worker had already stopped"
        | Error detail -> Alcotest.fail detail
      in
      let lock_path =
        Fs_compat.private_jsonl_lock_path (Partition.path ~base_path ~keeper_name)
      in
      Fun.protect ~finally:Keeper_registry.For_testing.clear (fun () ->
        ignore
          (admission_meta (Workspace.default_config base_path) keeper_name
           : Keeper_meta_contract.keeper_meta);
        record first;
        match
          Eio.Fiber.first
            (fun () ->
              Eio.Switch.run (fun sw ->
                `Ended (Worker.run ~sw ~clock ~net:None ~base_path ~keeper_name)))
            (fun () ->
              wait_until ~clock "the first root" (fun () -> roots () = 1);
              Unix.chmod lock_path 0o644;
              wake ();
              wait_until ~clock "the reported error" error_reported;
              Unix.chmod lock_path 0o600;
              record second;
              wake ();
              wait_until ~clock "the second root" (fun () -> roots () = 2);
              `Drained_again)
        with
        | `Drained_again -> ()
        | `Ended (Ok ()) -> Alcotest.fail "the worker returned without an error"
        | `Ended (Error fatal) -> Alcotest.fail (Worker.fatal_error_to_string fatal))))
;;

let test_cancelled_normal_batch_retains_owner_recovery () =
  run_eio_with_http_pool (fun ~sw ~net ~clock ->
    with_board_admission_workspace (fun config ->
      let meta = admission_meta config "cancelled-normal" in
      ignore (admission_post ~author:"baseline" ~title:"baseline");
      ignore (Keeper_world_observation.collect_board_events ~base_path:config.base_path ~meta);
      let held, resolve = Eio.Promise.create () in
      let first_pass = Fixture.start_server ~sw ~net ~clock
          ~on_request_before_reply:(fun () -> Eio.Promise.await held) (Fixture.Reply "{}") in
      let signal = ref None in
      let replacement_worker = ref None in
      with_first_pass ~endpoint:first_pass.base_url (fun () ->
        Fun.protect ~finally:(fun () -> ignore (Eio.Promise.try_resolve resolve ())) (fun () ->
          (try Eio.Switch.run (fun batch_sw ->
            Board_dispatch.set_board_signal_hook (fun addressed ->
              signal := Some addressed.Board_dispatch.signal;
              Keeper_keepalive_signal.wakeup_relevant_keeper_for_board_signal ~config
                ~dispatch_discoverable_post:(Keeper_board_attention_fanout.enqueue_discoverable_post ~sw:batch_sw ~clock ~config) addressed);
            ignore (admission_post ~author:"external" ~title:"cancelled research");
            Eio.Promise.await first_pass.first_request_arrived;
            let entry = Option.get (Keeper_registry.get ~base_path:config.base_path meta.name) in
            Keeper_registry.For_testing.unsafe_put_entry ~base_path:config.base_path meta.name
              { entry with Keeper_registry.lane = Keeper_lane.create () };
            replacement_worker := Some (Keeper_board_attention_worker_wake.register ~sw
              ~base_path:config.base_path ~keeper_name:meta.name |> Result.get_ok);
            (match Worker.For_testing.process_next ~now:(fun () -> 4.)
              ~worker_epoch:(Partition.Worker_epoch.generate ()) ~base_path:config.base_path ~keeper_name:meta.name
              ~prepare:(fun _ -> Alcotest.fail "replacement singleton bypassed batch ownership")
              ~execute:(fun ~before_visit:_ ~on_advance:_ _ -> Alcotest.fail "replacement singleton reached vendor") with
             | Ok Worker.Idle -> () | _ -> Alcotest.fail "replacement startup did not defer held batch");
            Eio.Switch.fail batch_sw Exit)
           with Exit -> ());
          (match Keeper_board_attention_worker_wake.request ~base_path:config.base_path ~keeper_name:meta.name with
           | Ok Keeper_board_attention_worker_wake.Coalesced -> ()
           | _ -> Alcotest.fail "replacement worker did not receive post-release fallback wake");
          (match Keeper_board_attention_worker_wake.await (Option.get !replacement_worker) with
           | Keeper_board_attention_worker_wake.Wake -> ()
           | Keeper_board_attention_worker_wake.Registration_closed -> Alcotest.fail "replacement registration was closed");
          let signal = Option.get !signal in
          let candidate = admission_candidate config meta signal in
          (match candidate.status with Candidate.Pending _ -> () | _ -> Alcotest.fail "cancel lost pending candidate");
          (match Partition.load ~base_path:config.base_path ~keeper_name:meta.name with
           | Ok [{ state = Partition.Ready; _ }] -> ()
           | _ -> Alcotest.fail "cancel did not return partition to ordinary recovery");
          Alcotest.(check bool) "cancel releases candidate admission" false
            (Keeper_board_attention_admission.blocked ~base_path:config.base_path ~candidate_id:candidate.candidate_id);
          let caught_up = Keeper_world_observation.collect_board_events ~base_path:config.base_path ~meta in
          Alcotest.(check int) "owner cursor still catches up after cancellation" 1 caught_up.posts_after_cursor;
          let recovered = admission_candidate config meta signal in
          Alcotest.(check string) "catchup preserves durable identity" candidate.candidate_id recovered.candidate_id))))
;;

let test_worker_skips_reserved_root_for_other_ready_work () =
  run_eio (fun ~sw:_ ~net:_ ~clock:_ ->
    with_temp_base "board-worker-reserved-oldest" (fun base_path ->
      let old = candidate "reserved-oldest" in
      let next = { (candidate "unreserved-next") with Candidate.recorded_at = 2. } in
      List.iter (fun candidate -> ignore (Candidate.record ~base_path candidate)) [old; next];
      let judgment : Candidate.judgment =
        { verdict = { Judgment.decision = Judgment.Not_relevant; rationale = "existing ordinary work" }
        ; slot_id = "prior-cli"; source = Candidate.Cli_lane_slot; judged_at = 3. } in
      ignore (Candidate.record_judgment ~base_path next judgment |> Result.get_ok);
      ignore (Partition.ensure_roots ~base_path ~keeper_name:old.keeper_name [old; next] |> Result.get_ok);
      let token = Keeper_board_attention_admission.reserve_batch ~base_path ~candidate_ids:[old.candidate_id] in
      Fun.protect ~finally:(fun () -> Keeper_board_attention_admission.release token) (fun () ->
        (match Worker.For_testing.process_next ~now:(fun () -> 4.)
          ~worker_epoch:(Partition.Worker_epoch.generate ()) ~base_path ~keeper_name:old.keeper_name
          ~prepare:(fun _ -> Alcotest.fail "reserved pending root entered preparation")
          ~execute:(fun ~before_visit:_ ~on_advance:_ _ -> Alcotest.fail "reserved pending root entered model") with
         | Ok _ -> () | Error detail -> Alcotest.fail detail);
        match Partition.load ~base_path ~keeper_name:old.keeper_name with
        | Error detail -> Alcotest.fail detail
        | Ok partitions ->
            let selected = List.find (fun (p : Partition.t) -> String.equal p.candidate_id next.candidate_id) partitions in
            (match selected.state with Partition.Completed _ | Partition.Settled _ -> ()
             | _ -> Alcotest.fail "reserved oldest blocked other Ready work"))))
;;

let test_normal_duplicate_payloads_use_persisted_signal_groups () =
  run_eio_with_http_pool (fun ~sw ~net ~clock ->
    with_board_admission_workspace (fun config ->
      let first = admission_meta config "persisted-first" in
      let second = admission_meta config "persisted-second" in
      ignore (admission_post ~author:"baseline" ~title:"baseline");
      List.iter (fun meta -> ignore (Keeper_world_observation.collect_board_events ~base_path:config.base_path ~meta)) [first; second];
      let answer _ body =
        let questions = Yojson.Safe.Util.(Yojson.Safe.from_string body |> member "questions" |> to_assoc) in
        let answers = List.map (fun (id, _) -> id, `Assoc
          ["type", `String "choice"; "choice", `String "not_relevant";
           "confidence", `Float 1.; "probabilities", `Assoc
             ["relevant", `Float 0.; "not_relevant", `Float 1.; "uncertain", `Float 0.]]) questions in
        `OK, Yojson.Safe.to_string (`Assoc ["model", `String "server-choice"; "answers", `Assoc answers]) in
      let first_pass = Fixture.start_server ~sw ~net ~clock (Fixture.Reply_with answer) in
      let current = ref None in
      with_first_pass ~endpoint:first_pass.base_url (fun () ->
        Eio.Switch.run (fun batch_sw ->
          Board_dispatch.set_board_signal_hook (fun addressed ->
            let signal = addressed.Board_dispatch.signal in
            current := Some signal;
            let persisted_signal = { signal with Board_dispatch.content = "older durable source evidence" } in
            let persisted_addressed = { addressed with Board_dispatch.signal = persisted_signal } in
            ignore (Candidate.record ~base_path:config.base_path
              (Candidate.of_board_signal ~meta:first ~author:Candidate.Human_author ~recorded_at:1. persisted_addressed));
            Keeper_keepalive_signal.wakeup_relevant_keeper_for_board_signal ~config
              ~dispatch_discoverable_post:(Keeper_board_attention_fanout.enqueue_discoverable_post ~sw:batch_sw ~clock ~config) addressed);
          ignore (admission_post ~author:"external" ~title:"payload research"));
        let signal = Option.get !current in
        let first_candidate = admission_candidate config first signal in
        let second_candidate = admission_candidate config second signal in
        Alcotest.(check string) "duplicate keeps complete old signal" "older durable source evidence" first_candidate.signal.content;
        List.iter (fun candidate -> match candidate.Candidate.status with
          | Candidate.Consumed _ -> () | _ -> Alcotest.fail "persisted-signal batch failed") [first_candidate; second_candidate];
        let requests = Fixture.request_bodies first_pass in
        Alcotest.(check int) "different persisted signals get separate requests" 2 (List.length requests);
        List.iter (fun body ->
          let json = Yojson.Safe.from_string body in
          let questions = Yojson.Safe.Util.(json |> member "questions" |> to_assoc) in
          Alcotest.(check int) "each exact source group has one question" 1 (List.length questions);
          let candidate = if List.mem_assoc first_candidate.candidate_id questions then first_candidate else second_candidate in
          Alcotest.(check bool) "request uses returned persisted signal" true
            (Yojson.Safe.Util.member "state" json = `Assoc ["signal", Candidate.signal_to_yojson candidate.signal])) requests)))
;;

let test_detached_normal_admission_revalidates_owner () =
  run_eio_with_http_pool (fun ~sw ~net ~clock ->
    with_board_admission_workspace (fun config ->
      let active = admission_meta config "still-active" in
      let removed = admission_meta config "withdrawn-removed" in
      let stopped = admission_meta config "withdrawn-stopped" in
      let paused = admission_meta config "withdrawn-paused" in
      let replaced = admission_meta config "withdrawn-replaced" in
      let metas = [active; removed; stopped; paused; replaced] in
      ignore (admission_post ~author:"baseline" ~title:"baseline");
      List.iter (fun meta -> ignore (Keeper_world_observation.collect_board_events ~base_path:config.base_path ~meta)) metas;
      let first_pass = Fixture.start_server ~sw ~net ~clock (Fixture.Reply "{}") in
      let signal = ref None in
      with_first_pass ~endpoint:first_pass.base_url (fun () ->
        Eio.Switch.run (fun batch_sw ->
          Board_dispatch.set_board_signal_hook (fun addressed ->
            signal := Some addressed.Board_dispatch.signal;
            Keeper_keepalive_signal.wakeup_relevant_keeper_for_board_signal ~config
              ~dispatch_discoverable_post:(Keeper_board_attention_fanout.enqueue_discoverable_post ~sw:batch_sw ~clock ~config) addressed;
            (* These registry mutations are synchronous, while the real child
               is at its first yield. Metadata remains present and unpaused. *)
            Keeper_registry.For_testing.unregister ~base_path:config.base_path removed.name;
            let change name f =
              let entry = Option.get (Keeper_registry.get ~base_path:config.base_path name) in
              Keeper_registry.For_testing.unsafe_put_entry ~base_path:config.base_path name (f entry) in
            change stopped.name (fun entry -> { entry with Keeper_registry.phase = Keeper_state_machine.Stopped });
            change paused.name (fun entry -> { entry with Keeper_registry.phase = Keeper_state_machine.Paused });
            change replaced.name (fun entry -> { entry with Keeper_registry.lane = Keeper_lane.create () }));
          ignore (admission_post ~author:"external" ~title:"withdrawn owner research"));
        let signal = Option.get !signal in
        List.iter (fun meta ->
          let candidates = Candidate.load_candidates ~base_path:config.base_path ~keeper_name:meta.Keeper_meta_contract.name |> Result.get_ok in
          Alcotest.(check int) "withdrawn owner has no newly admitted candidate" 0 (List.length candidates);
          Alcotest.(check bool) "withdrawn reservation released" false
            (Keeper_board_attention_admission.blocked ~base_path:config.base_path
               ~candidate_id:(Candidate.candidate_id_of_signal ~keeper_name:meta.name signal))) [removed; stopped; paused; replaced];
        match Fixture.request_bodies first_pass with
        | [body] ->
            let questions = Yojson.Safe.Util.(Yojson.Safe.from_string body |> member "questions" |> to_assoc) in
            Alcotest.(check int) "only current active owner is judged" 1 (List.length questions);
            Alcotest.(check bool) "current owner question present" true
              (List.mem_assoc (Candidate.candidate_id_of_signal ~keeper_name:active.name signal) questions)
        | _ -> Alcotest.fail "withdrawn owners changed vendor request count")))
;;

let test_first_pass_event_fanout_settles_and_defers () =
  run_eio_with_http_pool (fun ~sw ~net ~clock ->
    with_temp_base "board-event-fanout" @@ fun base_path ->
    let first = candidate "shared-event" in
    let make_keeper keeper_name =
      { first with Candidate.keeper_name
      ; candidate_id = Candidate.candidate_id_of_signal ~keeper_name first.signal
      ; keeper_context = `Assoc
          [ "lane_keeper_name", `String keeper_name
          ; "board_interests", `List [`String "runtime"] ] }
    in
    let second = make_keeper "beta" in
    let third = make_keeper "gamma" in
    let relevant = make_keeper "delta" in
    let excluded = make_keeper "excluded" in
    let missing = make_keeper "missing" in
    let invalid = make_keeper "invalid" in
    let candidates = [first; second; third; relevant; excluded; missing; invalid] in
    let private_model = "private-echo-in-model" and private_choice = "private-echo-in-choice" in
    let answer choice confidence =
      `Assoc [ "type", `String "choice"; "choice", `String choice
             ; "probabilities", `Assoc
                 (List.map (fun label -> label, `Float (if String.equal label choice then 0.8 else 0.1))
                    ["relevant"; "not_relevant"; "uncertain"])
             ; "confidence", `Float confidence ]
    in
    let response = Yojson.Safe.to_string (`Assoc
      [ "model", `String private_model
      ; "answers", `Assoc
          [first.candidate_id, answer "not_relevant" 1.0
          ;second.candidate_id, answer "uncertain" 1.0
          ;third.candidate_id, answer "not_relevant" 0.0
          ;invalid.candidate_id, answer private_choice 1.0
          ;relevant.candidate_id, answer "relevant" 1.0] ]) in
    let first_pass = Fixture.start_server ~sw ~net ~clock (Fixture.Reply response) in
    with_first_pass ~excluded_keepers:["excluded"] ~endpoint:first_pass.base_url (fun () ->
      List.iter (fun c -> match Candidate.record ~base_path c with
        | Candidate.Recorded _ -> ()
        | Candidate.Duplicate _ | Candidate.Record_error _ -> Alcotest.fail "record failed")
        candidates;
      let since_seq = last_log_seq () in
      Eio.Switch.run (fun batch_sw ->
        Keeper_board_attention_fanout.dispatch ~sw:batch_sw ~clock ~base_path candidates);
      check_private_values_absent ~since_seq [ private_model; private_choice; "test-system_one-key" ];
      let load c = match Candidate.load_candidates ~base_path ~keeper_name:c.Candidate.keeper_name with
        | Ok [c] -> c
        | _ -> Alcotest.fail "candidate ledger missing" in
      (match (load first).status with
       | Candidate.Consumed { resolution = Candidate.Judged_and_delivered { delivery = Candidate.Not_relevant; judgment }; _ } ->
         (match judgment.source with
          | Candidate.Vendor_system_one source ->
            Alcotest.(check string) "the durable answer still names the responding server's model"
              private_model source.answering_model_id
          | _ -> Alcotest.fail "wrong judgment source")
       | _ -> Alcotest.fail "confident answer did not settle");
      List.iter (fun c ->
        (match (load c).status with Candidate.Pending _ -> () | _ -> Alcotest.fail "review candidate consumed");
        match Keeper_board_attention_partition.load ~base_path ~keeper_name:c.keeper_name with
        | Ok [{ state = Keeper_board_attention_partition.Ready; _ }] -> ()
        | _ -> Alcotest.fail "review partition not returned to worker") [second; third; missing; invalid];
      (match (load excluded).status with Candidate.Pending _ -> () | _ -> Alcotest.fail "excluded candidate judged");
      (match (load relevant).status with Candidate.Pending _ -> () | _ -> Alcotest.fail "relevant delivery bypassed owner");
      (match Partition.load ~base_path ~keeper_name:relevant.keeper_name with
       | Ok [{ state = Partition.Completed _; _ }] -> ()
       | _ -> Alcotest.fail "relevant completion not durable");
      let event, receipt = fanout_entry ~since_seq first in
      (match json_field "answers" event with
       | Some (`List answers) ->
         let row (c : Candidate.candidate) =
           List.find_opt
             (fun answer -> json_field "candidate_id" answer = Some (`String c.candidate_id))
             answers
         in
         let said c =
           row c
           |> Option.map (fun answer ->
             json_field "answer" answer, json_field "confidence" answer)
         in
         List.iter (fun (c, reason) ->
             Alcotest.(check (option string)) "typed per-candidate failure" (Some reason)
               (Option.bind (row c) (json_string_field "reason")))
           [ missing, "missing_answer"; invalid, "invalid_choice" ];
         List.iter
           (fun (name, c, expected) ->
              Alcotest.(check bool) ("the event's row keeps the answer: " ^ name) true
                (said c = expected))
           [ "not relevant", first, Some (Some (`String "not_relevant"), Some (`Float 1.0))
           ; "uncertain", second, Some (Some (`String "uncertain"), Some (`Float 1.0))
           ; "under the floor", third, Some (Some (`String "not_relevant"), Some (`Float 0.0))
           ; "relevant", relevant, Some (Some (`String "relevant"), Some (`Float 1.0))
           ; "no answer", missing, Some (Some (`String "failed"), None)
           ; "invalid answer", invalid, Some (Some (`String "failed"), None)
           ; "never asked", excluded, None
           ]
       | _ -> Alcotest.fail "the event did not leave one row of answers");
      match Fixture.request_bodies first_pass with
      | [body] ->
        check_receipt receipt ~kind:"servers" ~order:None ~requested:"requested-model"
          ~endpoint:first_pass.base_url ~model:`Null ~body ~passed_over:[];
        let json = Yojson.Safe.from_string body in
        let questions = Yojson.Safe.Util.(json |> member "questions" |> to_assoc) in
        Alcotest.(check int) "one request carries eligible questions" 6 (List.length questions);
        Alcotest.(check bool) "excluded keeper is not sent" false (List.mem_assoc excluded.candidate_id questions);
        Alcotest.(check bool) "signal-only state" true
          (Yojson.Safe.Util.member "state" json = `Assoc ["signal", Candidate.signal_to_yojson first.signal])
      | _ -> Alcotest.fail "event did not make exactly one request"))
;;

let test_first_pass_event_fanout_failure_releases_claim () =
  run_eio_with_http_pool (fun ~sw ~net ~clock ->
    with_temp_base "board-event-fanout-failure" @@ fun base_path ->
    let c = thread_reply "failed-event" in
    let limited = Fixture.start_server ~sw ~net ~clock
        (Fixture.Reply_with (fun _ _ -> `Too_many_requests, "private-echo test-system_one-key")) in
    let first_pass = Fixture.start_server ~sw ~net ~clock (Fixture.Reply "{}") in
    with_first_pass ~endpoint:limited.base_url ~reserves:[first_pass.base_url] (fun () ->
      (match Candidate.record ~base_path c with
       | Candidate.Recorded _ -> ()
       | _ -> Alcotest.fail "record failed");
      let since_seq = last_log_seq () in
      Eio.Switch.run (fun batch_sw ->
        Keeper_board_attention_fanout.dispatch ~sw:batch_sw ~clock ~base_path [c]);
      let _, receipt = fanout_entry ~since_seq c in
      Alcotest.(check int) "the primary was tried" 1 (Fixture.post_count limited);
      check_visits "attempts" receipt
        [ (limited.base_url, "requested-model"), "rate_limited"
        ; (first_pass.base_url, "requested-model"), "response_unusable" ];
      Alcotest.(check bool) "no invented source on exhaustion" true
        (Option.is_none (json_field "provenance" receipt));
      check_private_values_absent ~since_seq [ "private-echo"; "test-system_one-key" ];
      check_other_reply (first_pass_signal (Fixture.request_bodies first_pass));
      (match Candidate.load_candidates ~base_path ~keeper_name:c.keeper_name with
       | Ok [{ status = Candidate.Pending _; _ }] -> ()
       | _ -> Alcotest.fail "failed batch changed the pending candidate");
      match Partition.load ~base_path ~keeper_name:c.keeper_name with
      | Ok [{ state = Partition.Ready; _ }] -> ()
      | _ -> Alcotest.fail "failed batch stranded a claimed partition"))
;;

(* The Board event keeps the Pending value it recorded. Meanwhile the candidate
   can be judged and consumed, and its settled receipt pruned. A root made from
   the held value would be judged a second time; the consumed candidate
   refuses that judgment and the root stays Completed in front of the owner. *)
let test_first_pass_event_fanout_leaves_a_candidate_consumed_since_its_event () =
  run_eio_with_http_pool (fun ~sw ~net ~clock ->
    with_temp_base "board-event-fanout-consumed" @@ fun base_path ->
    let c = candidate "consumed-before-fanout" in
    let response = Yojson.Safe.to_string (`Assoc
      [ "model", `String "server-choice"
      ; "answers", `Assoc
          [ c.candidate_id, `Assoc
              [ "type", `String "choice"; "choice", `String "not_relevant"
              ; "probabilities", `Assoc
                  [ "relevant", `Float 0.1; "not_relevant", `Float 0.8; "uncertain", `Float 0.1 ]
              ; "confidence", `Float 1.0 ] ] ]) in
    let first_pass = Fixture.start_server ~sw ~net ~clock (Fixture.Reply response) in
    with_first_pass ~endpoint:first_pass.base_url (fun () ->
      (match Candidate.record ~base_path c with
       | Candidate.Recorded _ -> ()
       | Candidate.Duplicate _ | Candidate.Record_error _ -> Alcotest.fail "record failed");
      Eio.Switch.run (fun batch_sw ->
        Keeper_board_attention_fanout.dispatch ~sw:batch_sw ~clock ~base_path [c]);
      (match Candidate.load_candidates ~base_path ~keeper_name:c.keeper_name with
       | Ok [{ status = Candidate.Consumed _; _ }] -> ()
       | _ -> Alcotest.fail "the first judgment did not consume the candidate");
      (* No candidate row is behind this cursor. *)
      (match
         Partition.prune_settled_and_consumed_behind_cursor
           ~base_path ~keeper_name:c.keeper_name (0.0, None)
       with
       | Ok (1, Ok 0) -> ()
       | Ok (receipts, Ok candidates) ->
         Alcotest.failf "pruned %d settled receipts and %d candidates instead of one receipt"
           receipts candidates
       | Ok (_, Error detail) -> Alcotest.fail detail
       | Error detail -> Alcotest.fail detail);
      (* [c] still says Pending, as the event's held value does. *)
      Eio.Switch.run (fun batch_sw ->
        Keeper_board_attention_fanout.dispatch ~sw:batch_sw ~clock ~base_path [c]);
      (match Partition.load ~base_path ~keeper_name:c.keeper_name with
       | Ok [] -> ()
       | Ok _ -> Alcotest.fail "a consumed candidate got a new root"
       | Error detail -> Alcotest.fail detail);
      Alcotest.(check int) "The decision server is asked once" 1 (List.length (Fixture.request_bodies first_pass))))
;;

let test_first_pass_adapter_sends_the_decisions_and_reads_not_relevant () =
  with_prompt_registry (fun () ->
  (match Prompt_registry.set_override Prompt_names.judge_board_policy board_policy_marker with
   | Ok () -> () | Error detail -> Alcotest.fail detail);
  run_eio_with_http_pool (fun ~sw ~net ~clock ->
    let candidate = candidate "board-attention-first-adapter" in
    let first_pass =
      Fixture.start_server ~sw ~net ~clock (Fixture.Reply (first_pass_response ~choice:"not_relevant" ()))
    in
    with_first_pass ~endpoint:first_pass.base_url (fun () ->
      let receipt, judged =
        match
          System_one_board_attention.judge_candidate
            ~clock
            ~destinations:(Masc_test_deps.direct_decision_servers
              ( { System_one_client.endpoint = first_pass.base_url
                 ; model = "requested-model"
                 ; api_key = "test-system_one-key"
                 }
              , [] ))
            ~candidate
            ()
        with
        | Ok answer -> answer
        | Error failure -> Alcotest.fail (System_one_board_attention.failure_detail failure)
      in
      let provenance = System_one_board_attention.provenance receipt in
      Alcotest.(check string)
        "the destination used by the adapter"
        first_pass.base_url
        provenance.destination_uri;
      Alcotest.(check string)
        "the model named in the decision response"
        "server-choice"
        provenance.answering_model_id;
      (match judged.assessment with
       | System_one_board_attention.Decided { Judgment.decision = Judgment.Not_relevant; _ } -> ()
       | System_one_board_attention.Decided { Judgment.decision = Judgment.Relevant; _ }
       | System_one_board_attention.Needs_review _ ->
         Alcotest.fail "a not_relevant answer decoded as another assessment");
      Alcotest.(check (option (float 0.0)))
        "the adapter returns the decision server's confidence"
        (Some 0.6)
        judged.confidence;
      match Fixture.request_bodies first_pass with
      | [ body ] ->
        Alcotest.(check string)
          "the adapter hashes the exact serialized body"
          (Agent_core_sha256.hex body)
          provenance.request_body_sha256;
        let request_json = Yojson.Safe.from_string body in
        let state, relevance =
          match request_json with
          | `Assoc fields ->
            ( List.assoc_opt "state" fields
            , match List.assoc_opt "questions" fields with
              | Some (`Assoc questions) -> List.assoc_opt "relevance" questions
              | Some _ | None -> None )
          | _ -> None, None
        in
        Alcotest.(check bool)
          "the decision server's state carries only the current signal"
          true
          (state = Some (`Assoc [ "signal", Candidate.signal_to_yojson candidate.signal ]));
        let interests =
          match Candidate.board_interests candidate with
          | Ok interests -> interests
          | Error detail -> Alcotest.failf "candidate interests failed: %s" detail
        in
        (match relevance with
         | Some (`Assoc question) ->
           Alcotest.(check (option string))
             "the relevance question is a choice"
             (Some "choice")
             (json_string_field "type" (`Assoc question));
           (match json_string_field "instructions" (`Assoc question) with
            | Some instructions ->
              Alcotest.(check bool) "System One request consumes the shared policy override" true
                (contains_substring ~needle:board_policy_marker instructions);
              Alcotest.(check bool)
                "the question names the keeper"
                true
                (contains_substring ~needle:(Printf.sprintf "%S" candidate.keeper_name) instructions);
              Alcotest.(check bool)
                "the question carries the keeper's interests"
                true
                (contains_substring
                   ~needle:
                     (Yojson.Safe.to_string
                        (`List (List.map (fun interest -> `String interest) interests)))
                   instructions)
            | None -> Alcotest.fail "the relevance question has no instructions");
           (match List.assoc_opt "criteria" question with
            | Some (`Assoc criteria) ->
              Alcotest.(check (list string))
                "the request offers every decision under its label"
                (Judgment.decision_tokens @ ["uncertain"])
                (List.map fst criteria);
              List.iter (fun (label, key) ->
                let expected = Prompt_registry.render_prompt_template key [] |> Result.get_ok in
                Alcotest.(check (option string)) "managed policy clause reaches the exact criterion"
                  (Some expected) (json_string_field label (`Assoc criteria)))
                ["relevant", Prompt_names.judge_board_policy_relevant;
                 "not_relevant", Prompt_names.judge_board_policy_not_relevant;
                 "uncertain", Prompt_names.judge_board_system_one_uncertain]
            | Some _ | None -> Alcotest.fail "the relevance question has no criteria map")
         | Some _ | None -> Alcotest.fail "the request carries no relevance question")
      | bodies ->
        Alcotest.failf "expected one request to System One, saw %d" (List.length bodies))))
;;

let test_missing_board_policy_never_dispatches () =
  with_prompt_registry (fun () ->
  with_temp_base "missing-board-policy-" (fun dir ->
  run_eio_with_http_pool (fun ~sw ~net ~clock ->
    let candidate = candidate "missing-board-policy" in
    let first_pass = Fixture.start_server ~sw ~net ~clock (Fixture.Reply "{}") in
    Prompt_registry.clear ();
    Prompt_registry.set_markdown_dir dir;
    let destinations =
      Masc_test_deps.direct_decision_servers ({ endpoint = first_pass.base_url; model = "fixture"; api_key = "fixture" }, []) in
    Alcotest.(check bool) "missing shared policy rejects one System One question" true
      (Result.is_error (System_one_board_attention.judge_candidate ~clock ~destinations ~candidate ()));
    Alcotest.(check bool) "missing shared policy rejects a System One batch" true
      (Result.is_error (System_one_board_attention.judge_candidates ~clock ~destinations ~candidates:(candidate, []) ()));
    Alcotest.(check int) "no System One dispatch without policy" 0 (Fixture.post_count first_pass);
    match prepare_exact ~net:(Some net) candidate with
    | Error (Exact_flow.Prompt_contract_unavailable _) -> ()
    | Error _ | Ok _ -> Alcotest.fail "full lane did not expose its unavailable prompt contract")))
;;

let decision_client_seats () =
  match Runtime_official_client_seats.scheduler ~provider_id:"decision_client" with
  | Some scheduler -> scheduler
  | None -> Alcotest.fail "no seats for the decision client"
;;

(* The client never starts: another request is holding its sole permit.
   A policy publication must end the wait without needing that permit. *)
let check_exclusion_while_queued ~sw ~clock ~keeper_id ~http_route =
  let module Seats = Llm_provider.Slot_scheduler in
  let client_route =
    match System_one_config.for_keeper (System_one_config.current ()) Context_review ~keeper_id with
    | Ok route -> route
    | Error reason -> Alcotest.fail (System_one_config.unavailable_reason_to_string reason)
  in
  let seats = decision_client_seats () in
  let evaluate destinations =
    let question = System_one_types.Choice
        { instructions = "Choose"; criteria = [ "yes", None; "no", None ] } in
    System_one_client.evaluate ~clock ~destinations ~state:`Null ~questions:[ "q", question ] ()
  in
  let withdrawn = function
    | Error failure when System_one_client.withdrawn_before_dispatch failure -> ()
    | _ -> Alcotest.fail "the superseded route did not stop before dispatch"
  in
  Eio.Time.with_timeout_exn clock Fixture.fixture_wait_seconds @@ fun () ->
  Seats.with_permit ~admission_class:Standard seats @@ fun () ->
  let pending = Eio.Fiber.fork_promise ~sw (fun () -> evaluate client_route) in
  let rec await_queue () =
    if (Seats.snapshot seats).queue_length > 0 then ()
    else if Eio.Promise.is_resolved pending then Alcotest.fail "the question bypassed its busy account"
    else (Eio.Fiber.yield (); await_queue ())
  in
  await_queue ();
  let policy = (Option.get (Runtime.source_config ())).system_one in
  Masc_test_deps.with_system_one_policy { policy with excluded_keepers = [ keeper_id ] } @@ fun () ->
  withdrawn (Eio.Promise.await_exn pending);
  Alcotest.(check int) "the cancelled question left the client queue" 0 (Seats.snapshot seats).queue_length;
  withdrawn (evaluate http_route)
;;

let board_route keeper_id =
  match System_one_config.for_keeper (System_one_config.current ()) Board_attention ~keeper_id with
  | Ok route -> route
  | Error reason -> Alcotest.fail (System_one_config.unavailable_reason_to_string reason)
;;

let check_order_receipt destinations reserve order reason receipt =
  match System_one_client.identify_all destinations, List.rev (Fixture.request_bodies reserve) with
  | (primary, [ selected ]), body :: _ ->
    check_receipt receipt ~kind:"order" ~order:(Some order) ~requested:selected.model
      ~endpoint:selected.destination_uri ~model:(`String selected.model) ~body
      ~passed_over:[ (primary.destination_uri, primary.model), reason ]
  | _ -> Alcotest.fail "missing primary or reserve request"
;;

(* A busy official client and one with a future reset both give way to the
   HTTP account. Neither was asked. Only the reset belongs to the account. *)
let check_mixed_order ~clock ~base_path ~reserve ~response
    (item : Candidate.candidate) (peer : Candidate.candidate) =
  let policy = (Option.get (Runtime.source_config ())).system_one in
  Masc_test_deps.with_system_one_policy
    { policy with routes = [ Board_attention, Model_order "mixed" ] } @@ fun () ->
  let destinations = board_route item.keeper_name in
  let primary, _ = System_one_client.identify_all destinations in
  let client_outcome () = List.assoc_opt primary (System_one_client.destination_outcomes ()) in
  let prior = client_outcome () in
  let check_reason = check_order_receipt destinations reserve "mixed" in
  let lane = List.find (fun lane -> Runtime_lane.id lane = "mixed") (Runtime.lanes ()) in
  let client = match Runtime_lane.ordered_candidates lane with
    | [ id; _ ] -> Option.get (Runtime.get_runtime_by_id id)
    | _ -> Alcotest.fail "expected an official client and one HTTP account"
  in
  let held = candidate "order-held" in
  response := Fixture.openai_response (`Assoc [ "relevance", `String "not_relevant" ]);
  Fun.protect ~finally:Runtime_quota_window.reset_for_testing (fun () ->
    Runtime_quota_window.note_exhausted ~source:Runtime_quota_window.Provider_quota_refused
      ~scope:(Runtime_instance.quota_scope_of_runtime client) ~resets_at:(Time_compat.now () +. 3600.);
    match System_one_board_attention.judge_candidate ~clock ~destinations ~candidate:held () with
    | Ok (receipt, _) ->
      check_reason "account_held" (`Assoc (System_one_board_attention.receipt_fields receipt))
    | Error failure -> Alcotest.fail (System_one_board_attention.failure_detail failure));
  let a = item.candidate_id, `String "relevant" in
  let b = peer.candidate_id, `String "uncertain" in
  response := Fixture.openai_response (`Assoc [ b; a ]);
  List.iter (fun c ->
    match Candidate.record ~base_path c with
    | Candidate.Recorded _ -> ()
    | _ -> Alcotest.fail "batch candidate was not recorded") [ item; peer ];
  let since_seq = last_log_seq () in
  let before = Fixture.post_count reserve in
  Eio.Time.with_timeout_exn clock Fixture.fixture_wait_seconds (fun () ->
    Llm_provider.Slot_scheduler.with_permit ~admission_class:Standard (decision_client_seats ()) (fun () ->
      Eio.Switch.run (fun batch_sw ->
        Keeper_board_attention_fanout.dispatch ~sw:batch_sw ~clock ~base_path [ item; peer ])));
  Alcotest.(check int) "both candidates share one reserve request" (before + 1) (Fixture.post_count reserve);
  let event, receipt = fanout_entry ~since_seq item in
  check_reason "seats_full" receipt;
  Alcotest.(check bool) "neither skip marks the client as refusing" true (client_outcome () = prior);
  let answers = Yojson.Safe.Util.(member "answers" event |> to_list) in
  List.iter (fun (id, choice) ->
    match List.find_opt (fun row -> json_string_field "candidate_id" row = Some id) answers with
    | Some row when json_field "answer" row = Some choice && json_field "confidence" row = Some `Null -> ()
    | _ -> Alcotest.fail "the batch did not match the decisions by candidate ID") [ a; b ];
  match Partition.load ~base_path ~keeper_name:item.keeper_name,
        Partition.load ~base_path ~keeper_name:peer.keeper_name with
  | Ok [{ state = Partition.Completed _; _ }], Ok [{ state = Partition.Ready; _ }] -> ()
  | _ -> Alcotest.fail "only the uncertain answer should return to review"
;;

(* Publish all three loopback accounts from runtime.toml, as at boot.
   The first answers outside the declared labels. The reserve may settle
   the item or request a full Board judgment. *)
let test_model_order_decides_without_a_decision_server () =
  with_prompt_registry @@ fun () ->
  with_temp_base "board-order-" @@ fun base_path ->
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let net = Eio.Stdenv.net env and clock = Eio.Stdenv.clock env in
  Eio_context.with_test_env ~net ~clock ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw @@ fun () ->
  Adopted_workspace.with_adopted None @@ fun () ->
  Masc_test_deps.with_process_env "OPENROUTER_API_KEY" (Some "fixture-key") @@ fun () ->
  let saved = Runtime_config_commit.For_testing.snapshot () in
  let startup = Runtime_startup_state.get () in
  let catalog = Llm_provider.Catalog_snapshot.current () in
  Fun.protect ~finally:(fun () ->
    ignore (Runtime_exact_output_registry.unpublish ());
    Llm_provider.Catalog_snapshot.publish catalog;
    Runtime_config_commit.For_testing.restore saved;
    Runtime_startup_state.set startup) @@ fun () ->
  Llm_provider.Catalog_snapshot.reset ();
  let respond choice = Fixture.openai_response (`Assoc [ "relevance", `String choice ]) in
  let rejected = Fixture.start_server ~sw ~net ~clock (Fixture.Reply (respond "unknown")) in
  let response = ref (respond "not_relevant") in
  let reserve = Fixture.start_server ~sw ~net ~clock
      (Fixture.Reply_with (fun _ _ -> `OK, !response)) in
  let full_candidate = candidate "order-needs-review" in
  let comment = discovery_comment "order-comment-review" in
  let full = Fixture.start_server ~sw ~net ~clock
      (Fixture.Replies
         [ Fixture.openai_response (judgment_output ~candidate_id:full_candidate.candidate_id)
         ; Fixture.openai_response (unrelated_comment_output ~candidate_id:comment.candidate_id) ]) in
  let config_path = Filename.concat base_path "runtime.toml" in
  let account name endpoint = Printf.sprintf {|
[providers.%s]
protocol = "openai-compatible-http"
catalog-provider = "openrouter"
endpoint = %S
connect-timeout-s = 60.0
exact-body-timeout-s = 60.0
[providers.%s.credentials]
type = "env"
key = "OPENROUTER_API_KEY"
|} name endpoint name in
  let text = Printf.sprintf {|
[runtime]
default = "main"
%s%s%s
[providers.decision_client]
protocol = "claude-code"
command = "/usr/bin/true"
max-concurrent = 1
[runtime.services.claude-code]
accounts = ["decision_client"]
[runtime.services.claude-code.models.claude-haiku-5-5]
max-context = 200000
[runtime.services.openrouter]
accounts = ["primary", "reserve", "full"]
[runtime.services.openrouter.models."z-ai/glm-5.3-flash"]
max-context = 128000
tools-support = true
[runtime.orders.main]
steps = [{ service = "openrouter", model = "z-ai/glm-5.3-flash", accounts = ["full"] }]
[runtime.orders.triage]
steps = [{ service = "openrouter", model = "z-ai/glm-5.3-flash", accounts = ["primary", "reserve"] }]
[runtime.orders.review]
steps = [{ service = "claude-code", model = "claude-haiku-5-5" }]
[runtime.orders.mixed]
steps = [
  { service = "claude-code", model = "claude-haiku-5-5" },
  { service = "openrouter", model = "z-ai/glm-5.3-flash", accounts = ["reserve"] },
]
[system_one]
order = "main"
context_review = true
board_attention_confidence_floor = 1.0
[system_one.routes]
board_attention = "triage"
context_review = "review"
|} (account "primary" rejected.base_url) (account "reserve" reserve.base_url)
     (account "full" full.base_url) in
  Fs_compat.save_file config_path text;
  (match Runtime.init_default ~config_path with
   | Ok () -> ()
   | Error detail -> Alcotest.fail detail);
  Server_runtime_bootstrap.publish_exact_output_registry ();
  let main = List.find (fun lane -> Runtime_lane.id lane = "main") (Runtime.lanes ()) in
  let full_id = match Runtime_lane.ordered_candidates main with
    | [ id ] -> id
    | _ -> Alcotest.fail "the full judgment needs one account" in
  let execute candidate =
    let since_seq = last_log_seq () in
    let prepared = match prepare_exact ~net:(Some net) candidate with
      | Ok prepared -> prepared
      | Error _ -> Alcotest.fail "decision fixture was not admitted" in
    match Exact_flow.execute ~clock ~callback_error_to_string:Fun.id
            ~before_visit:(fun _ -> Ok ()) ~on_advance:(fun ~left:_ ~next:_ -> Ok ()) prepared with
    | Ok verdict -> verdict
    | Error error ->
      let first = terminal_first_pass_entries ~since_seq ~candidate_id:candidate.candidate_id in
      Alcotest.failf "first decision %s, posts primary=%d reserve=%d full=%d, full judgment %s"
        (Yojson.Safe.to_string (`List first)) (Fixture.post_count rejected)
        (Fixture.post_count reserve) (Fixture.post_count full) (Exact_flow.error_detail error)
  in
  let item = candidate "order-chooses" in
  let destinations = board_route item.keeper_name in
  let check_order = check_order_receipt destinations reserve "triage" "response_unusable" in
  let since_seq = last_log_seq () in
  let before = board_attention_run_ids () in
  let decided = execute item in
  Alcotest.(check bool) "first decisions are not recorded as visits of the full Board lane" true
    (Option.is_none (new_board_attention_run_full ~before).slot_observations);
  (match decided.source, decided.verdict.decision, Fixture.request_bodies reserve with
   | Candidate.Vendor_system_one provenance, Judgment.Not_relevant, [ sent ] ->
     Alcotest.(check string) "the accepted request has the reserve's actual wire digest"
       (Agent_core_sha256.hex sent) provenance.request_body_sha256
   | _ -> Alcotest.fail "the named order did not arrive at the reserve's decision");
  Alcotest.(check int) "the invalid label advanced within the order" 1 (Fixture.post_count rejected);
  Alcotest.(check int) "a complete order judgment needs no second judgment" 0 (Fixture.post_count full);
  (match terminal_first_pass_entries ~since_seq ~candidate_id:item.candidate_id with
   | [ evidence ] when json_field "confidence" evidence = Some `Null -> check_order evidence
   | _ -> Alcotest.fail "order choice was given invented confidence");
  response := respond "uncertain";
  let before = board_attention_run_ids () in
  let reviewed = execute full_candidate in
  (match reviewed.source, reviewed.verdict.decision with
   | Candidate.Exact_attempt _, Judgment.Relevant ->
     Alcotest.(check int) "explicit uncertainty requested the Board lane" 1 (Fixture.post_count full)
   | _ -> Alcotest.fail "uncertainty did not reach the full Board judgment");
  (match (new_board_attention_run_full ~before).slot_observations with
   | Some (Ok [ visit ]) ->
     Alcotest.(check string) "only the full judgment ran on the Board lane" full_id visit.slot_id
   | _ -> Alcotest.fail "the Board lane mixed first decisions into its own observations");
  response := respond "relevant";
  let since_comment = last_log_seq () in
  let confirmed = execute comment in
  (match confirmed.source, confirmed.verdict.decision with
   | Candidate.Exact_attempt _, Judgment.Not_relevant ->
     Alcotest.(check int) "a positive discovery comment went to full review" 2 (Fixture.post_count full)
   | _ -> Alcotest.fail "the first model alone would have woken a reader for an unrelated comment");
  (match terminal_first_pass_entries ~since_seq:since_comment ~candidate_id:comment.candidate_id with
   | [ entry ] when json_string_field "answer" entry = Some "comment_review"
                    && json_field "confidence" entry = Some `Null -> check_order entry
   | _ -> Alcotest.fail "the order's comment review lost its reason or invented confidence");
  let outcomes = System_one_client.destination_outcomes () in
  (match System_one_client.evaluate ~clock ~destinations ~state:`Null ~questions:[] () with
   | Error ({ first_attempt = { refusal = Not_dispatched _; _ }; later_attempts = [] } as failure) ->
     Alcotest.(check bool) "a malformed request is not a policy withdrawal" false
       (System_one_client.withdrawn_before_dispatch failure);
     Alcotest.(check bool) "an invalid local request does not mark a model as refusing" true
       (System_one_client.destination_outcomes () = outcomes)
   | _ -> Alcotest.fail "an empty question set was dispatched");
  let peer =
    { item with keeper_name = "beta"
    ; candidate_id = Candidate.candidate_id_of_signal ~keeper_name:"beta" item.signal
    ; keeper_context =
        `Assoc [ "lane_keeper_name", `String "beta"; "board_interests", `List [ `String "docs" ] ]
    }
  in
  let a = item.candidate_id, `String "relevant" in
  let b = peer.candidate_id, `String "uncertain" in
  check_mixed_order ~clock ~base_path ~reserve ~response item peer;
  List.iter (fun (reason, fields) ->
    let before = Fixture.post_count reserve in
    response := Fixture.openai_response (`Assoc fields);
    (match System_one_board_attention.judge_candidates ~clock ~destinations ~candidates:(item, [peer]) () with
     | Error _ -> ()
     | Ok _ -> Alcotest.failf "the model order accepted a batch with %s" reason);
    Alcotest.(check int) "the reserve's answer ended this order" (before + 1)
      (Fixture.post_count reserve))
    [ "a missing answer", [ a ]
    ; "a repeated ID", [ a; b; b ]
    ; "an extra ID", [ a; b; "other", `String "relevant" ]
    ; "an unoffered choice", [ a; peer.candidate_id, `String "other" ] ];
  let counts () = Fixture.post_count rejected, Fixture.post_count reserve in
  let before = counts () in
  check_exclusion_while_queued ~sw ~clock ~keeper_id:item.keeper_name ~http_route:destinations;
  Alcotest.(check (pair int int)) "a withdrawn HTTP route dispatches nothing" before (counts ())
;;

let suites =
  [ ( "system one first"
    , [ Alcotest.test_case "named model order, invalid label and full judgment" `Quick
            test_model_order_decides_without_a_decision_server
      ; Alcotest.test_case "missing policy stops both model transports" `Quick
            test_missing_board_policy_never_dispatches
      ; Alcotest.test_case "normal producer batches owner cursor catchup" `Quick
            test_normal_discoverable_producer_batches_owner_cursor_catchup
      ; Alcotest.test_case "detached normal admission revalidates current owner" `Quick
            test_detached_normal_admission_revalidates_owner
      ; Alcotest.test_case "normal duplicate payloads use exact persisted signal groups" `Quick
            test_normal_duplicate_payloads_use_persisted_signal_groups
      ; Alcotest.test_case "the worker outlives a ledger error before a claim" `Quick
            test_worker_outlives_a_ledger_error_before_a_claim
      ; Alcotest.test_case "cancelled normal batch retains owner recovery" `Quick
            test_cancelled_normal_batch_retains_owner_recovery
      ; Alcotest.test_case "worker skips reserved oldest for other Ready work" `Quick
            test_worker_skips_reserved_root_for_other_ready_work
      ; Alcotest.test_case "off switch releases skipped discoverable admission" `Quick
            test_off_switch_releases_discoverable_admission
      ; Alcotest.test_case "admission uses canonical workspace scope" `Quick
            test_admission_uses_canonical_workspace_scope
      ; Alcotest.test_case "worker rechecks admission after preparation" `Quick
            test_worker_rechecks_admission_after_prepare
      ; Alcotest.test_case "event fanout settles confident answers and defers review" `Quick
            test_first_pass_event_fanout_settles_and_defers
      ; Alcotest.test_case "failed event fanout releases the claim" `Quick
            test_first_pass_event_fanout_failure_releases_claim
      ; Alcotest.test_case "event fanout leaves a candidate consumed since its event" `Quick
            test_first_pass_event_fanout_leaves_a_candidate_consumed_since_its_event
      ; Alcotest.test_case
            "a relevant first answer is kept"
            `Quick
            test_first_pass_relevant_is_kept
      ; Alcotest.test_case "a review route cannot receive unrouted Board content" `Quick
            test_board_without_a_route_uses_only_full_judgment
      ; Alcotest.test_case "discovered comment needs full confirmation before delivery" `Quick
            test_comment_requires_a_confirmed_positive
      ; Alcotest.test_case
            "a confident not-relevant first answer is kept"
            `Quick
            test_first_pass_confident_not_relevant_is_kept
      ; Alcotest.test_case
            "a first decision below the settle floor is judged again by the LLM lane"
            `Quick
            test_first_pass_low_confidence_is_judged_again
      ; Alcotest.test_case
            "an explicit uncertain first answer is judged again by the LLM lane"
            `Quick
            test_first_pass_uncertain_is_judged_again
      ; Alcotest.test_case
            "a first decision at the settle floor is kept"
            `Quick
            test_first_pass_confidence_at_the_floor_settles
      ; Alcotest.test_case "invalid confidence delegates to the LLM lane" `Quick
            test_first_pass_invalid_confidence_is_judged_again
      ; Alcotest.test_case
            "a low-confidence first decision entry includes the CLI fallback"
            `Quick
            test_first_pass_low_confidence_cli_fallback_is_in_the_terminal_entry
      ; Alcotest.test_case
            "a first choice the question did not offer goes to the LLM lane"
            `Quick
            test_first_pass_choice_outside_the_question_is_judged_again
      ; Alcotest.test_case
            "the adapter offers every decision and reads not_relevant"
            `Quick
            test_first_pass_adapter_sends_the_decisions_and_reads_not_relevant
      ] )
  ]
