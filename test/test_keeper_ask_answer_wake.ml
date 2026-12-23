(* The loop between a human answering and the Keeper that asked.

   Before this, an answer was validated, written to the log, and the request
   returned 200 — and the Keeper was never told. It could only find out by
   calling masc_ask_status, and nothing prompted it to. In a live workspace
   with ten Keepers and a month of history, not one question had ever been
   asked: asking was a dead end.

   These tests cover the two halves that close it. The wake has to survive the
   durable queue, and the row the Keeper reads has to carry what the human
   actually said. *)

open Masc
open Alcotest

(* The production peek, read back as the exact pending selection. *)
let select_ready ~now ~ready state =
  Option.bind (Keeper_event_queue_state.peek_when ~now ~ready state) (fun source ->
    List.find_opt
      (fun (selection : Keeper_event_queue_state.pending_selection) ->
         Keeper_event_queue.stimulus_identity_equal selection.source source)
      (Keeper_event_queue_state.pending_selections state))
;;

(* The production loader with the production peek. *)
let select_queue_entry ~base_path ~keeper_name ~now ~ready =
  Keeper_event_queue_persistence.load_state_result ~base_path ~keeper_name
  |> Result.map (select_ready ~now ~ready)
;;

let choice ~id ~label =
  match Keeper_ask.choice ~choice_id:id ~label () with
  | Ok c -> c
  | Error e -> failf "choice: %s" (Keeper_ask.invalid_choice_to_string e)
;;

let question ~id ~header ~choices =
  match
    Keeper_ask.question ~question_id:id ~header ~prompt:("Which way for " ^ header ^ "?")
      ~choices ~mode:Keeper_ask.Single ~free_text:Keeper_ask.Choices_only
  with
  | Ok q -> q
  | Error e -> failf "question: %s" (Keeper_ask.invalid_question_to_string e)
;;

let ask_with questions =
  match
    Keeper_ask.ask ~ask_id:"ask-1" ~keeper_name:"alpha" ~questions ~context:"why"
      ~continuation:(Keeper_continuation_channel.unrouted "test")
      ~asked_at:100. ()
  with
  | Ok a -> a
  | Error e -> failf "ask: %s" (Keeper_ask.invalid_ask_to_string e)
;;

let answers_for ask submissions =
  match Keeper_ask.parse_answers ~ask ~submissions with
  | Ok answers -> answers
  | Error failures ->
    failf "answers: %s"
      (String.concat ", " (List.map Keeper_ask.invalid_answer_to_string failures))
;;

let responder =
  { Keeper_ask.surface = Surface_ref.Dashboard { session_id = None }
  ; actor_id = Some "U1"
  ; display_name = Some "Vincent"
  }
;;

let meta =
  let json =
    `Assoc
      [ ("name", `String "alpha")
      ; ("trace_id", `String "trace-ask-alpha")
      ]
  in
  match Masc_test_deps.meta_of_json_fixture json with
  | Ok meta -> meta
  | Error err -> failf "meta: %s" err
;;

let contains haystack needle =
  let hn = String.length haystack and nn = String.length needle in
  let rec at i = i + nn <= hn && (String.sub haystack i nn = needle || at (i + 1)) in
  at 0
;;

(* The wake carries a pointer, so it has to come back out of the durable queue
   as the same pointer. A writer without a matching reader is how the field
   would go quiet. *)
let test_the_wake_survives_the_queue () =
  let payload =
    { Keeper_event_queue.ask_id = "ask-1"
    ; channel = Keeper_continuation_channel.unrouted "test"
    }
  in
  let stimulus =
    { Keeper_event_queue.post_id = Keeper_event_queue.ask_answered_post_id payload
    ; urgency = Keeper_event_queue.Normal
    ; arrived_at = 12.5
    ; payload = Keeper_event_queue.Ask_answered payload
    }
  in
  match
    Keeper_event_queue.stimulus_of_yojson (Keeper_event_queue.stimulus_to_yojson stimulus)
  with
  | Error e -> failf "the wake did not survive the queue: %s" e
  | Ok back ->
    (match back.Keeper_event_queue.payload with
     | Keeper_event_queue.Ask_answered read ->
       check string "ask_id" "ask-1" read.Keeper_event_queue.ask_id
     | _ -> fail "decoded as some other stimulus")
;;

(* One answer per question, so the ask id alone identifies the wake. *)
let test_the_wake_is_keyed_by_the_question () =
  let key ask_id =
    Keeper_event_queue.ask_answered_post_id
      { Keeper_event_queue.ask_id
      ; channel = Keeper_continuation_channel.unrouted "test"
      }
  in
  check string "keyed by the ask" "keeper-ask:ask-1" (key "ask-1");
  check bool "different asks do not collide" false
    (String.equal (key "ask-1") (key "ask-2"))
;;

(* The Keeper reads labels, not identities. Answers reference choice ids so
   that rewording a choice cannot orphan them — which means the row has to do
   the resolving, or the Keeper is handed an opaque id. *)
let test_the_row_says_what_the_human_picked () =
  let ask =
    ask_with
      [ question ~id:"q1" ~header:"deploy"
          ~choices:
            [ choice ~id:"c1" ~label:"roll forward"
            ; choice ~id:"c2" ~label:"roll back"
            ]
      ]
  in
  let answers = answers_for ask [ "q1", Keeper_ask.Chose { choice_ids = [ "c2" ] } ] in
  let row =
    Keeper_world_observation.pending_board_event_of_ask_answer ~meta ~ask ~answers
      ~responder ~answered_at:200.
  in
  check bool "the label, not the id" true
    (contains (Option.get row.Keeper_world_observation.preview) "roll back");
  check bool "the id is not what the Keeper reads" false
    (contains (Option.get row.Keeper_world_observation.preview) "c2");
  check bool "which question" true
    (contains (Option.get row.Keeper_world_observation.preview) "deploy");
  check string "who answered" "Vincent" row.Keeper_world_observation.author;
  check string "identity points back at the ask" "keeper-ask:ask-1"
    row.Keeper_world_observation.post_id
;;

(* Free text and a declined question are answers too; neither may come through
   blank. *)
let test_written_and_skipped_answers_are_readable () =
  let ask =
    ask_with
      [ (match
           Keeper_ask.question ~question_id:"q1" ~header:"notes" ~prompt:"Anything?"
             ~choices:[]
             ~mode:Keeper_ask.Single
             ~free_text:(Keeper_ask.Free_text_allowed { hint = None })
         with
         | Ok q -> q
         | Error e -> failf "question: %s" (Keeper_ask.invalid_question_to_string e))
      ]
  in
  let written =
    Keeper_world_observation.pending_board_event_of_ask_answer ~meta ~ask
      ~answers:(answers_for ask [ "q1", Keeper_ask.Wrote "ship it on Friday" ])
      ~responder ~answered_at:200.
  in
  check bool "the words the human wrote" true
    (contains (Option.get written.Keeper_world_observation.preview) "ship it on Friday");
  let skipped =
    Keeper_world_observation.pending_board_event_of_ask_answer ~meta ~ask
      ~answers:(answers_for ask [ "q1", Keeper_ask.Skipped ])
      ~responder ~answered_at:200.
  in
  check bool "a declined question still says so" true
    (contains (Option.get skipped.Keeper_world_observation.preview) "skipped")
;;

let test_complete_multi_question_answers_reach_the_prompt () =
  let written_question id header =
    match Keeper_ask.question ~question_id:id ~header ~prompt:header ~choices:[]
        ~mode:Keeper_ask.Single
        ~free_text:(Keeper_ask.Free_text_allowed { hint = None }) with
    | Ok question -> question
    | Error error -> fail (Keeper_ask.invalid_question_to_string error)
  in
  let ask = ask_with
      [ written_question "format" "행사 형태"
      ; written_question "details" "확정 정보"
      ] in
  let format = String.concat " " (List.init 80 (fun _ -> "허구의 오프라인 전시입니다.")) in
  let details = "2026-10-17 14:00–17:00 / 은빛정류장 전시실 / 무료. 주최와 링크는 미정이며 만들지 마세요." in
  let row = Keeper_world_observation.pending_board_event_of_ask_answer
      ~meta ~ask
      ~answers:(answers_for ask
        [ "format", Keeper_ask.Wrote format; "details", Keeper_ask.Wrote details ])
      ~responder ~answered_at:200. in
  let fields = Keeper_unified_prompt.For_testing.board_event_fields row in
  let answers = List.assoc "answers" fields |> Yojson.Safe.from_string
      |> Yojson.Safe.Util.to_list in
  check (list string) "complete answers retain exact per-question identities"
    ["format";"details"]
    (List.map (fun value -> Yojson.Safe.Util.(value |> member "question_id" |> to_string)) answers);
  check (list string) "all question answers survive model-facing field projection"
    [format;details]
    (List.map (fun value -> Yojson.Safe.Util.(value |> member "response" |> member "text" |> to_string)) answers);
  check bool "display answer and short excerpt are not repeated in model input" false
    (List.mem_assoc "preview" fields || List.mem_assoc "latest_external_preview" fields)
;;

(* The row is what the turn renders. Left out of the rendered set, the Keeper
   is woken with an empty pending-events list — a wake it cannot act on, which
   is the failure this whole change is about. *)
let test_the_row_is_one_the_turn_renders () =
  let ask =
    ask_with
      [ question ~id:"q1" ~header:"deploy" ~choices:[ choice ~id:"c1" ~label:"yes" ] ]
  in
  let row =
    Keeper_world_observation.pending_board_event_of_ask_answer ~meta ~ask
      ~answers:(answers_for ask [ "q1", Keeper_ask.Chose { choice_ids = [ "c1" ] } ])
      ~responder ~answered_at:200.
  in
  check bool "rendered" true (Keeper_world_observation.is_board_activity_event row)
;;

(* No Board post stands behind this row. Marked as a human's post, the Keeper
   read it as one it could fetch and burned a masc_board_post_get on
   "Invalid post_id: keeper-ask" — seen four times in one live run before this
   was corrected. *)
let test_the_row_is_not_a_board_post () =
  let ask =
    ask_with
      [ question ~id:"q1" ~header:"deploy" ~choices:[ choice ~id:"c1" ~label:"yes" ] ]
  in
  let row =
    Keeper_world_observation.pending_board_event_of_ask_answer ~meta ~ask
      ~answers:(answers_for ask [ "q1", Keeper_ask.Chose { choice_ids = [ "c1" ] } ])
      ~responder ~answered_at:200.
  in
  check bool "nothing to fetch" true
    (row.Keeper_world_observation.post_kind = Board.System_post)

;;

(* Recording the answer and telling the Keeper are one act, so the route cannot
   report success when only the first half happened. An operator who reads 200
   stops thinking about it while the Keeper waits forever. *)
let test_a_recorded_answer_is_a_success () =
  let status, body =
    Server_routes_http_keeper_asks.ask_answer_response ~ask_id:"ask-1"
      ~actor:"test-operator" ~answer_count:1 ~open_remaining:0
  in
  check bool "success" true (status = `OK);
  (match body with
   | `Assoc fields ->
     check bool "recorded" true (List.assoc_opt "recorded" fields = Some (`Bool true));
     check bool "no separate delivery claim" false (List.mem_assoc "delivered" fields);
     check bool "nothing to explain" false (List.mem_assoc "error" fields)
   | _ -> fail "the body is not an object")
;;

module Wake = Keeper_ask_answer_wake
module Queue = Keeper_registry_event_queue

let with_persistence_clock f =
  let base_path = Filename.temp_file "masc-ask-answer-wake-" "" in
  Unix.unlink base_path;
  Unix.mkdir base_path 0o700;
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let config = Workspace.default_config base_path in
  ignore (Workspace.init config ~agent_name:(Some "test-operator"));
  let owners = ref [] in
  let ensure_keeper keeper_name =
    let meta = match Masc_test_deps.meta_of_json_fixture
        (`Assoc [ "name", `String keeper_name; "activation_mode", `String "manual" ]) with
      | Ok meta -> meta | Error error -> fail error in
    (match Keeper_meta_store.replace_snapshot config meta with
     | Ok _ -> () | Error error -> fail error);
    ignore (Keeper_registry.register_offline ~base_path keeper_name meta);
    owners := keeper_name :: !owners in
  let rec remove path =
    if Sys.is_directory path then (
      Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path);
      Unix.rmdir path)
    else Unix.unlink path in
  Fun.protect ~finally:(fun () ->
      List.iter (Keeper_registry.For_testing.unregister ~base_path) !owners;
      Fs_compat.clear_fs ();
      remove base_path)
    (fun () -> f (Eio.Stdenv.clock env) config ensure_keeper)
;;

let with_persistence f =
  with_persistence_clock (fun _clock -> f)
;;

(* Run the real SDK handler: input preparation changes the run carrier after
   handler entry, then storage and answered input must retain the first owner. *)
let test_ask_producer_keeps_frozen_source_through_answer () =
  with_persistence @@ fun config ensure_keeper ->
  ensure_keeper "alpha";
  ignore (Masc_test_deps.init_unified_tool_registry ());
  let base_path = config.Workspace.base_path in
  let cell = Keeper_tool_call_log.create_turn_ctx_cell () in
  let set_source trace turn =
    Keeper_tool_call_log.set_turn_context ~cell ~agent_name:"alpha"
      ~trace_id:trace ~keeper_turn_id:turn ~turn:999 ~task_id:"current-execution-task" () in
  set_source "producer-trace" 17;
  let publication_recovery : Keeper_publication_recovery_availability.turn_context =
    {provider=Keeper_publication_recovery_availability.non_runtime_provider;keeper_name="alpha"} in
  let handler = Keeper_tools_agent_core_handler.make_keeper_tool_handler ~principal:None
      ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
      ~name:"masc_ask" ~input_schema:Tool_schemas_operator_surface.ask.Masc_domain.input_schema
      ~config ~meta ~publication_recovery
      ~ctx_snapshot:(Keeper_context_runtime.create ~eio:false ~system_prompt:"Ask source fixture")
      ~keeper_turn_id:(fun () -> Some 900)
      ~source_context:(fun () -> Some (Keeper_tool_call_log_context.get_turn_context_record ~cell ()))
      ~prepare_input:(fun input -> set_source "later-same-keeper-run" 900; Ok input) () in
  let arguments = `Assoc
      ["questions",`List [`Assoc ["header",`String "decision";"prompt",`String "Which original action?";
        "mode",`String "single";"free_text",`Bool true]];
       "task_id",`String "explicit-related-task";"goal_id",`String "explicit-related-goal"] in
  let result = handler arguments in
  check bool "real SDK handler records question" true (Tool_result.is_success result);
  let ask_id = Tool_result.message result |> Yojson.Safe.from_string
      |> Yojson.Safe.Util.member "ask_id" |> Yojson.Safe.Util.to_string in
  let read_original () = match Keeper_ask_store.rows_result ~base_path ~keeper_name:"alpha" with
    | Ok (Keeper_ask_store.Stored_rows rows) -> List.assoc ask_id rows
    | Ok Missing_log -> fail "real handler did not persist its Ask"
    | Error error -> fail (Keeper_ask_store.read_error_to_string error) in
  let ask,_ = read_original () in
  check (option string) "related Task is never replaced by execution Task"
    (Some "explicit-related-task") ask.task_id;
  check (option string) "original source includes trace and absolute Keeper turn"
    (Some "producer-trace#17") (Option.map Ids.Turn_ref.to_string ask.source_turn_ref);
  Keeper_ask_store.answer ~admit:(fun _ -> Ok ()) ~base_path ~keeper_name:"alpha" ~ask_id
    ~submissions:["q1",Keeper_ask.Wrote "keep original action"] ~responder ~now:200.
    |> Result.get_ok |> ignore;
  (match read_original () with
   | original_ask,Keeper_ask.Answered_by {answers;responder;answered_at} ->
       let row = Keeper_world_observation.pending_board_event_of_ask_answer
           ~meta ~ask:original_ask ~answers ~responder ~answered_at in
       let origin = Keeper_unified_prompt.For_testing.board_event_fields row
           |> List.assoc "ask_origin" |> Yojson.Safe.from_string in
       check string "canonical answer keeps the producer identity after other work"
         "producer-trace#17" Yojson.Safe.Util.(origin |> member "source_turn_ref" |> to_string)
   | _,(Keeper_ask.Open | Keeper_ask.Withdrawn_because _) -> fail "answer not stored");
  let call_unobserved ?source_turn_ref arguments =
    let ctx : Mcp_tool_runtime_ask.context = {config;agent_name="alpha";arguments} in
    let result = Mcp_tool_runtime_ask.handle_ask ?source_turn_ref
        ~tool_name:"masc_ask" ~start_time:(Tool_timing.start ()) ctx |> Option.get in
    check bool "unobserved callers can still ask" true (Tool_result.is_success result);
    let id = Tool_result.message result |> Yojson.Safe.from_string
        |> Yojson.Safe.Util.member "ask_id" |> Yojson.Safe.Util.to_string in
    Keeper_ask_store.open_asks ~base_path ~keeper_name:"alpha"
      |> List.find (fun (ask : Keeper_ask.ask) -> ask.ask_id=id) in
  let forged = match arguments with
    | `Assoc fields -> `Assoc (("source_turn_ref",`String "forged-source#123")::fields)
    | _ -> fail "fixture arguments" in
  let external_ask = call_unobserved forged in
  check bool "a client argument cannot supply host provenance" true (external_ask.source_turn_ref=None);
  Keeper_tool_call_log.set_turn_context ~cell ~agent_name:"alpha" ~turn:123 ~keeper_turn_id:123 ();
  let partial = Keeper_tool_call_log_context.get_turn_context_record ~cell () in
  let partial_ask = call_unobserved ?source_turn_ref:(Keeper_tool_call_log_context.source_turn_ref partial) arguments in
  check bool "a turn number without its trace cannot acquire provenance" true
    (partial_ask.source_turn_ref=None);
  let event = Keeper_ask.event_to_json (Keeper_ask.Asked ask) in
  let malformed = match event with
    | `Assoc fields -> `Assoc (List.map (function
        | "ask",`Assoc fields -> "ask",`Assoc (List.map (function
            | "source_turn_ref",_ -> "source_turn_ref",`String "missing-turn-coordinate"
            | field -> field) fields)
        | field -> field) fields)
    | _ -> fail "canonical Asked event" in
  check bool "malformed stored source is refused" true
    (Result.is_error (Keeper_ask.event_of_json malformed))
;;

let record_open_ask ~base_path ~keeper_name ~ask_id ?task_id () =
  let continuation = Keeper_continuation_channel.dashboard ~thread_id:"original-ask-thread" |> Result.get_ok in
  let ask = Keeper_ask.ask ~ask_id ~keeper_name
      ~questions:[ question ~id:"q1" ~header:"deploy" ~choices:[ choice ~id:"c1" ~label:"yes" ] ]
      ~context:"original task" ?task_id ~continuation ~asked_at:100. () |> Result.get_ok in
  (match Keeper_ask_store.record_ask ~base_path ask with
   | Ok () -> () | Error error -> fail error);
  ask
;;

let deploy_answer = [ "q1", Keeper_ask.Chose { choice_ids = [ "c1" ] } ]

(* An answer written straight to the ask log, with no queue pointer. *)
let persist_answer ~base_path ~keeper_name ~ask_id ?task_id ?(answered_at = 200.) () =
  let ask = record_open_ask ~base_path ~keeper_name ~ask_id ?task_id () in
  (match Keeper_ask_store.answer ~admit:(fun _ -> Ok ()) ~base_path ~keeper_name ~ask_id
      ~submissions:deploy_answer ~responder ~now:answered_at with
   | Ok _ -> () | Error error -> fail (Keeper_ask_store.answer_failure_to_string error));
  ask
;;

let pending_asks ~base_path ~keeper_name =
  match Keeper_event_queue_persistence.load_result ~base_path ~keeper_name with
  | Error error -> fail error
  | Ok queue -> Keeper_event_queue.to_list queue
      |> List.filter_map (fun (source : Keeper_event_queue.stimulus) ->
          match source.payload with
          | Keeper_event_queue.Ask_answered payload -> Some (source, payload)
          | Keeper_event_queue.Board_signal _ | Board_routing_pending _ | Board_attention _ | Bootstrap
          | Composition_completed _ | Schedule_due _
          | Tool_result_ready _ | Check_run_finished _ | Fork_completed _
          | Connector_attention _ | Hitl_resolved _ | Completion_authority_rejected _
          | Task_outcome _ | Task_cancelled _ | Workspace_message _ | Delegate_completed _
          | Patchbay_event _ -> None)
;;

let terminalize_answer ~base_path ~keeper_name source =
  let selection = match select_queue_entry ~base_path ~keeper_name ~now:300. ~ready:(fun _ -> true) with
    | Ok (Some selection) -> selection
    | Ok None -> fail "answer source was not admitted"
    | Error error -> fail error in
  Keeper_reaction_ledger.record_event_queue_turn_started ~base_path ~keeper_name source;
  match Queue.terminalize_pending_turn_completed_result ~base_path keeper_name ~applied_at:301. ~selection with
  | Ok (Queue.Turn_source_acked _) -> ()
  | Ok Queue.Turn_selection_withdrawn -> fail "answer source was withdrawn"
  | Error error -> fail error
;;

let refusal_text = function
  | Wake.Answer_refused failure -> Keeper_ask_store.answer_failure_to_string failure
  | Wake.Keeper_intake_held _ -> "a shutdown holds the Keeper's intake"
  | Wake.Keeper_queue_unavailable detail -> "queue unavailable: " ^ detail
;;

let answer_as_the_route ~base_path ~keeper_name ~ask_id ~now =
  Wake.answer ~base_path ~keeper_name ~ask_id ~submissions:deploy_answer ~responder ~now
;;

(* One question from a running turn: the real tool handler records it, the
   answer route commits the pointer, and the turn that pointer wakes reads its
   channel from the pointer alone. *)
(* [turn_kind] is what the run sets before its first request: a Discord
   chat operation's turn is [Direct], a turn the event queue woke is
   [Autonomous]. *)
let deploy_question ~mode =
  `Assoc
    [ "header", `String "deploy"; "prompt", `String "Deploy now?"; "mode", `String mode
    ; "choices", `List [ `Assoc [ "label", `String "yes" ]; `Assoc [ "label", `String "no" ] ]
    ]
;;

let ask_call_in_turn ~config ~keeper_name ?continuation_channel ?turn_kind
    ?(questions = [ deploy_question ~mode:"single" ]) () =
  let publication_recovery : Keeper_publication_recovery_availability.turn_context =
    { provider = Keeper_publication_recovery_availability.non_runtime_provider; keeper_name } in
  let source_context () =
    Option.map
      (fun turn_kind ->
         { Keeper_tool_call_log_context.empty_turn_context with turn_kind = Some turn_kind })
      turn_kind in
  let handler = Keeper_tools_agent_core_handler.make_keeper_tool_handler ~principal:None
      ~capability_surface:(Masc_test_deps.keeper_capability_surface ())
      ~name:"masc_ask" ~input_schema:Tool_schemas_operator_surface.ask.Masc_domain.input_schema
      ~config ~meta ~publication_recovery
      ~ctx_snapshot:(Keeper_context_runtime.create ~eio:false ~system_prompt:"Ask channel fixture")
      ~keeper_turn_id:(fun () -> Some 1) ~source_context
      ?continuation_channel () in
  handler (`Assoc [ "questions", `List questions ])
;;

let ask_result_in_turn ~config ~keeper_name ?continuation_channel ?turn_kind ?questions () =
  let result = ask_call_in_turn ~config ~keeper_name ?continuation_channel ?turn_kind ?questions () in
  check bool "the question is recorded" true (Tool_result.is_success result);
  Tool_result.message result |> Yojson.Safe.from_string
;;

let ask_in_turn ~config ~keeper_name ?continuation_channel ?turn_kind () =
  ask_result_in_turn ~config ~keeper_name ?continuation_channel ?turn_kind ()
  |> Yojson.Safe.Util.member "ask_id" |> Yojson.Safe.Util.to_string
;;

let ask_status_row ~config ~keeper_name ~ask_id =
  let status = Mcp_tool_runtime_ask.handle_ask_status ~tool_name:"masc_ask_status"
      ~start_time:(Tool_timing.start ())
      { Mcp_tool_runtime_ask.config; agent_name = keeper_name
      ; arguments = `Assoc [ "ask_id", `String ask_id ] }
    |> Option.get |> Tool_result.message |> Yojson.Safe.from_string in
  match Yojson.Safe.Util.(status |> member "asks" |> to_list) with
  | [ row ] -> row
  | rows -> fail (Printf.sprintf "expected one status row, got %d" (List.length rows))
;;

let channel_after_answer ~base_path ~keeper_name ~ask_id =
  (match Wake.answer ~base_path ~keeper_name ~ask_id ~submissions:deploy_answer ~responder ~now:200. with
   | Ok _ -> () | Error failure -> fail (refusal_text failure));
  match List.filter (fun (_, (payload : Keeper_event_queue.ask_answered)) ->
      String.equal payload.ask_id ask_id) (pending_asks ~base_path ~keeper_name) with
  | [ source, _ ] ->
    Keeper_unified_turn.continuation_channel_of_wake ~keeper_name (Keeper_registry.Woken [ source.payload ])
  | _ -> fail "the recorded answer has no single pointer"
;;

(* Only a Slack or Discord answer gets a turn of its conversation alone, so
   only those conversations are recorded; these answers come back as the
   Keeper's own work, the delegated turn's to the Keeper that asked and not
   its caller. *)
let test_an_answer_from_elsewhere_returns_to_the_keeper () =
  with_persistence @@ fun config ensure_keeper ->
  ensure_keeper "alpha";
  ignore (Masc_test_deps.init_unified_tool_registry ());
  let base_path = config.Workspace.base_path in
  let own = Keeper_continuation_channel.keeper ~keeper_name:"alpha" |> Result.get_ok in
  List.iter (fun (asked_from, continuation_channel) ->
      let ask_id = ask_in_turn ~config ~keeper_name:"alpha" ?continuation_channel () in
      check bool asked_from true
        (match channel_after_answer ~base_path ~keeper_name:"alpha" ~ask_id with
         | Some channel -> Keeper_continuation_channel.same_route channel own
         | None -> false))
    [ "a turn with no channel", None
    ; "a dashboard turn"
      , Some (Keeper_continuation_channel.dashboard ~thread_id:"dashboard-thread" |> Result.get_ok)
    ; "a turn another Keeper delegated"
      , Some (Keeper_continuation_channel.keeper ~keeper_name:"beta" |> Result.get_ok)
    ; "an unrouted turn", Some (Keeper_continuation_channel.unrouted "no originating connector")
    ]
;;

(* A question asked in Slack is shown there as the Keeper's own post. With
   every post held for an operator, the post is held too: the request that waits
   is the whole message, and nothing was sent. *)
let slack_thread () =
  Keeper_continuation_channel.slack_direct_message ~sender_team_id:(Some "T1")
    ~direct_messages_team_id:"T1" ~team_id:(Some "T1") ~channel_id:"D0ALPHA1"
    ~thread_ts:(Some "1765960000.000100") ~user_id:"U1" |> Result.get_ok
;;

let test_slack_answer_requires_the_original_post () =
  with_persistence @@ fun config ensure_keeper ->
  let keeper_name = "alpha" in
  ensure_keeper keeper_name;
  ignore (Masc_test_deps.init_unified_tool_registry ());
  let base_path = config.Workspace.base_path in
  let ask_id = ask_in_turn ~config ~keeper_name ~continuation_channel:(slack_thread ()) () in
  let ask = List.hd (Keeper_ask_store.open_asks ~base_path ~keeper_name) in
  let body, blocks = Keeper_ask_slack_message.interactive ~redaction:Keeper_secret_redaction.empty ask
    |> Option.get in
  check bool "a plain text section shows the title without Markdown marks" true
    (String.starts_with ~prefix:"deploy\n\n" body);
  let row = List.nth blocks 1 in
  let field = Yojson.Safe.Util.member in
  let button = List.hd (Yojson.Safe.Util.to_list (field "elements" row)) in
  let action = `Assoc (("block_id", field "block_id" row) :: Yojson.Safe.Util.to_assoc button) in
  let message_id = "1765960001.000200" in
  let press = Slack_ask_choice.decode (`Assoc
    [ "type", `String "block_actions"; "team", `Assoc [ "id", `String "T1" ]
    ; "user", `Assoc [ "id", `String "U1"; "team_id", `String "T1" ]
    ; "container", `Assoc [ "type", `String "message"; "channel_id", `String "D0ALPHA1"
                          ; "message_ts", `String message_id ]
    ; "message", `Assoc [ "user", `String "UBOT"; "ts", `String message_id; "blocks", `List blocks
                        ; "thread_ts", `String "1765960000.000100" ]
    ; "actions", `List [ action ] ]) |> Option.get in
  let module A = Keeper_ask_interaction in
  let press_as ?(bot = "UBOT") role =
    A.slack ~base_path ~keeper_name ~app_team_id:"T1" ~bot_user_id:(Some bot) ~role ~now:200. press
  in
  let submit ?bot role = press_as ?bot (fun _ -> Ok role)
  in
  let remember message_id =
    Keeper_ask_store.remember_delivery ~base_path ~keeper_name ~ask_id ~message_id |> Result.get_ok
  in
  check bool "message identity required" true (submit Owner = Not_this_message);
  remember "1765960001.000300";
  check bool "other post in same thread" true (submit Owner = Not_this_message);
  remember message_id;
  check bool "other bot" true (submit ~bot:"UOTHER" Owner = Not_this_message);
  check bool "code guests cannot decide" true (submit Code_guest = Not_authorized);
  check bool "no approval for an outsider" true (submit Outside = Not_authorized);
  let change_before_admission next =
    let current = ref (Ok Connector_laws.Owner) in
    press_as (fun _ -> let before = !current in current := next; before)
  in
  check bool "revoked while waiting for intake" true
    (change_before_admission (Ok Outside) = Not_authorized);
  check bool "unreadable while waiting for intake" true
    (change_before_admission (Error ()) = Retry);
  check int "withdrawn authority leaves the question open" 1
    (Keeper_ask_store.open_ask_count ~base_path ~keeper_name);
  check int "no pointer yet" 0 (List.length (pending_asks ~base_path ~keeper_name));
  check bool "first owner answer" true (submit Owner = Recorded);
  check bool "duplicate" true (submit Owner = Already_answered);
  check int "one pointer" 1 (List.length (pending_asks ~base_path ~keeper_name));
  match Keeper_ask_store.settled ~base_path ~keeper_name ~ask_id with
  | Some (Answered_by { answers = [ { response = Chose { choice_ids = [ id ] }; _ } ]; responder; _ }) ->
    check string "recorded choice ID" "c1" id;
    check (option string) "clicker's identity" (Some "U1") responder.actor_id
  | _ -> fail "answer did not survive the log"
;;

let pending_posts ~base_path =
  match Keeper_approval_queue.list_pending_entries_for_workspace ~base_path with
  | Ok entries -> List.map (fun (entry : Keeper_approval_queue_rules_types.pending_approval) -> entry.input) entries
  | Error _ -> fail "pending approvals are unreadable"
;;

let holding_every_post config f =
  Keeper_approval_queue.For_testing.reset_runtime_state ();
  Fun.protect ~finally:Keeper_approval_queue.For_testing.reset_runtime_state (fun () ->
    (match Keeper_approval_queue.install_persistence ~base_path:config.Workspace.base_path with
     | Ok _ -> ()
     | Error _ -> fail "the approval queue did not open");
    (match Keeper_gate_mode.set config ~actor:"test" Keeper_gate_mode.Manual with
     | Ok _ -> ()
     | Error detail -> fail detail);
    f ())
;;

let with_slack_app ?(team_id = "T1") ~keeper_name f =
  let previous = Env_config_slack.connector_state () in
  Env_config_slack.configure_connector Enabled;
  Slack_apps.set_keeper_apps ~folder_problems:[]
    [ keeper_name, Slack_apps.Starting { bot_token = "test-bot-token" } ];
  Fun.protect ~finally:(fun () ->
    Slack_apps.set_keeper_apps ~folder_problems:[] [];
    Env_config_slack.configure_connector previous) (fun () ->
    let bot : Slack_app.bot_identity =
      { bot_user_id = "UALPHABOT"; team_id; bot_app_id = "AALPHA1"; bot_name = None
      ; team_name = None } in
    (match Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some bot.bot_app_id) with
     | Ok () -> ()
     | Error _ -> fail "the fixture's Slack app did not open");
    f ())
;;

let with_slack_owner f =
  with_persistence_clock @@ fun clock config ensure_keeper ->
  let keeper = "alpha" in
  let base_path = config.Workspace.base_path in
  Masc_test_rbac_fixture.with_fixture ~base_path ~operator_keepers:[ keeper ] @@ fun fixture ->
  let link = Masc_test_rbac_fixture.register_slack_owner ~app_id:"AALPHA1" fixture ~keeper
      ~owner:fixture.admin_user_id ~team:"T1" ~user:"U1" in
  ensure_keeper keeper;
  ignore (Masc_test_deps.init_unified_tool_registry ());
  holding_every_post config @@ fun () ->
  with_slack_app ~keeper_name:keeper @@ fun () ->
  f clock config fixture link
;;

let registered_thread fixture =
  let registration =
    Masc_test_rbac_fixture.slack_owner_link fixture ~keeper:"alpha" |> Authz_record.Hash.to_hex in
  Keeper_continuation_channel.with_slack_registration (slack_thread ()) registration
  |> Result.get_ok
;;

let test_an_answer_returns_to_the_slack_conversation_that_asked () =
  with_slack_owner @@ fun _clock config fixture _link ->
  let keeper_name = "alpha" and base_path = config.Workspace.base_path in
  let thread = registered_thread fixture in
  let ask_id = ask_in_turn ~config ~keeper_name ~continuation_channel:thread () in
  let row = ask_status_row ~config ~keeper_name ~ask_id in
  check bool "status identifies the conversation without disclosing the registration" true
    (Yojson.Safe.equal (Yojson.Safe.Util.member "continuation" row)
       (Keeper_continuation_channel.to_yojson (slack_thread ())));
  match channel_after_answer ~base_path ~keeper_name ~ask_id with
  | None -> fail "the woken turn has no channel"
  | Some channel ->
    check bool "the answer keeps the original private route" true
      (Keeper_continuation_channel.same_route channel thread);
    let module Delivery = Keeper_wake_reply_delivery in
    let origin = Delivery.origin ~keeper_name channel in
    check bool "the owner hears how to post to the same thread" true
      (String_util.contains_substring (Delivery.render ~origin_channel:(Some origin))
         "keeper_surface_post with surface slack");
    (match Delivery.origin ~keeper_name (slack_thread ()) with
     | Takes_no_posts _ -> ()
     | Takes_posts _ -> fail "an unregistered route inherited the owner's instructions")
;;

let test_slack_answer_waits_for_the_verified_app () =
  with_slack_owner @@ fun clock _config fixture _link ->
  let keeper_name = "alpha" in
  let channel = registered_thread fixture in
  let bot, bot_token = Slack_apps.open_keeper_bot ~keeper_name |> Option.get in
  Slack_apps.set_keeper_apps ~folder_problems:[]
    [ keeper_name, Slack_apps.Bot_checked { bot_token; bot } ];
  let answer channel =
    Keeper_event_queue.Ask_answered { ask_id = "answered"; channel }
  in
  let route clock payloads =
    Keeper_unified_turn.await_continuation_channel_of_wake ~keeper_name ~clock
      (Keeper_registry.Woken payloads)
  in
  let wake = [ answer channel ] in
  check bool "a pending hello leaves the wake queued without a clock" true
    (route None wake = Error `Verification_pending);
  check bool "unrelated origins never wait for this hello" true
    (route None (answer (slack_thread ()) :: wake) = Ok None);
  Eio.Switch.run @@ fun sw ->
  let reply = Eio.Fiber.fork_promise ~sw (fun () -> route (Some clock) wake) in
  Eio.Fiber.yield ();
  check bool "reply delivery has not been decided yet" false (Eio.Promise.is_resolved reply);
  (match Slack_apps.claim_keeper_hello ~keeper_name ~bot ~app_id:(Some bot.bot_app_id) with
   | Ok () -> ()
   | Error _ -> fail "the app did not return");
  match Eio.Promise.await_exn reply with
  | Ok (Some origin) ->
    check bool "the answer keeps its registration" true
      (Keeper_continuation_channel.same_route channel origin);
    check bool "the owner can post to the recovered thread" true
      (Keeper_chat_writer.takes_posts ~keeper_name (Some origin) = Ok ())
  | Ok None | Error `Verification_pending -> fail "the verified thread was lost"
;;

let test_a_question_asked_in_slack_goes_to_that_thread_through_the_gate () =
  with_slack_owner @@ fun _clock config fixture _link ->
  let base_path = config.Workspace.base_path in
  let open Yojson.Safe.Util in
  (* A chat turn, as the Slack connector starts one: its kind is set, so a
     Discord origin read off this conversation would refuse the question. *)
  let result =
    ask_result_in_turn ~config ~keeper_name:"alpha" ~continuation_channel:(registered_thread fixture)
      ~turn_kind:Turn_record.Direct () in
  check bool "no Discord post for a Slack question" true (member "discord_post" result = `Null);
  let outcome = member "slack_post" result in
  if member "state" outcome <> `String "waiting_for_approval" then
    fail ("the post does not wait for an operator: " ^ Yojson.Safe.to_string outcome);
  check bool "and for which approval" true (member "approval_id" outcome <> `Null);
  (match pending_posts ~base_path with
   | [ input ] ->
     check string "to the conversation that asked" "D0ALPHA1" (input |> member "channel_id" |> to_string);
     check string "approved question carries its identity" (member "ask_id" result |> to_string)
       (member "ask_id" input |> to_string);
     check string "in its thread" "1765960000.000100" (input |> member "thread_ts" |> to_string);
     check bool "the registered owner gets native controls" true
       (Option.is_some (Slack_ask_choice.first_action_id (member "blocks" input)))
   | inputs -> fail (Printf.sprintf "expected one held post, got %d" (List.length inputs)));
  check int "the question is open meanwhile" 1
    (Keeper_ask_store.open_ask_count ~base_path ~keeper_name:"alpha")
;;

let replay_held_question ?slack_question_edit ~config ~slack_send () =
  let module Approval = Keeper_approval_queue in
  let base_path = config.Workspace.base_path in
  let pending = match Approval.list_pending_entries_for_workspace ~base_path with
    | Ok [ entry ] -> entry
    | Ok _ | Error _ -> fail "expected one held question"
  in
  let id = pending.id and continuation_channel = pending.continuation_channel in
  let replay =
    match Keeper_tool_in_process_runtime.connector_post_replay_of_gate_input pending.input with
    | Ok replay -> replay
    | Error detail -> fail detail
  in
  (match Approval.resolve_with_policy ~base_path ~id
      ~decision:Keeper_approval_queue_rules_types.Decision.Approve
      ~source:Keeper_approval_queue_rules_types.Human_operator () with
   | Ok _ -> ()
   | Error error -> fail (Approval.resolve_error_to_string error));
  let gate_grant =
    Keeper_gate.cycle_grant_of_resolution
      { approval_id = id; decision = Keeper_event_queue.Hitl_approved; channel = continuation_channel }
    |> Option.get
  in
  let result = Keeper_tool_in_process_runtime.For_testing.replay_connector_post_with_senders
      ~config ~meta ~continuation_channel ~gate_grant ~slack_send ?slack_question_edit replay in
  check bool "the exact approval reached replay" true
    (Approval.approved_resolution_state ~base_path ~id = Ok Keeper_approval_queue_result.Resolution_consumed);
  result
;;

let test_slack_fallback_needs_the_current_owner_and_workspace () =
  let run change =
    with_slack_owner @@ fun _clock config fixture link ->
    let base_path = config.Workspace.base_path and keeper_name = "alpha" in
    let questions = [ deploy_question ~mode:"single"; deploy_question ~mode:"multi" ] in
    let result = ask_result_in_turn ~config ~keeper_name ~questions
        ~continuation_channel:(registered_thread fixture) ~turn_kind:Turn_record.Direct () in
    let open Yojson.Safe.Util in
    check string "fallback is held for approval" "waiting_for_approval"
      (result |> member "slack_post" |> member "state" |> to_string);
    (match pending_posts ~base_path with
     | [ input ] ->
       check bool "the whole question needs the dashboard" true
         (Option.is_none (Slack_ask_choice.first_action_id (member "blocks" input)))
     | _ -> fail "expected one held Slack post");
    let replay () =
      let sent = ref false in
      let result = replay_held_question ~config
          ~slack_send:(fun ~thread_ts:_ ~channel:_ ~content:_ ~blocks:_ ~mention_user_ids:_ ->
            sent := true;
            Ok (Some "1765960001.000200")) () in
      match change, result.disposition, result.failure_effect_disposition with
      | `Unchanged, Tool_result.Completed (), _ ->
        check bool "the authorised fallback was posted" true !sent
      | (`Unlinked | `Moved), Tool_result.Failed Tool_result.Policy_rejection, Proven_pre_effect ->
        check bool "the stale approval sent nothing" false !sent
      | _ -> failf "unexpected fallback replay result: %s" result.raw_output
    in
    (match change with
     | `Unchanged -> replay ()
     | `Moved -> with_slack_app ~team_id:"T2" ~keeper_name replay
     | `Unlinked ->
       (match Authz_slack_link.unlink fixture.zone ~person:fixture.admin_user_id link with
        | Ok () -> ()
        | Error error -> fail (Authz_slack_link.error_to_string error));
       replay ());
    check int "the question stays open" 1 (Keeper_ask_store.open_ask_count ~base_path ~keeper_name)
  in
  List.iter run [ `Unchanged; `Unlinked; `Moved ]
;;

let test_post_history_survives_a_missing_receipt ~replace () =
  with_slack_owner @@ fun _clock config fixture _link ->
  let base_path = config.Workspace.base_path and keeper_name = "alpha" in
  let ask_id = ask_in_turn ~config ~keeper_name ~continuation_channel:(registered_thread fixture)
    ~turn_kind:Turn_record.Direct () in
  let blocked = Filename.concat (Common.masc_dir_from_base_path ~base_path) "keeper_ask/delivery" in
  Fs_compat.save_file blocked "a regular file, not a directory";
  let posted = ref None and updates = ref [] in
  let result = replay_held_question ~config
    ~slack_send:(fun ~thread_ts:_ ~channel:_ ~content ~blocks ~mention_user_ids:_ ->
      check bool "the question is only sent once" true (Option.is_none !posted);
      check bool "the original had controls" true
        (Option.is_some (Slack_ask_choice.first_action_id (`List blocks)));
      posted := Some content;
      if replace then
        List.iter (fun app_id ->
            ignore (Masc_test_rbac_fixture.register_slack_owner ~app_id fixture ~keeper:keeper_name
                ~owner:fixture.admin_user_id ~team:"T1" ~user:"U1"))
          [ "AREPLACED"; "AALPHA1" ];
      Ok (Some "1765960001.000400"))
    ~slack_question_edit:(fun ~channel_id ~ts ~text:_ ~blocks ->
      updates := (channel_id, ts, Slack_ask_choice.first_action_id (`List blocks))
        :: !updates;
      Ok ()) () in
  check bool "only the original registration may remove controls on the confirmed message" true
    (!updates = if replace then [] else [ "D0ALPHA1", "1765960001.000400", None ]);
  check bool "delivery cannot be retried" true
    (result.failure_effect_disposition = Tool_result.Proven_post_effect);
  let rows = Keeper_chat_store.load ~base_dir:base_path ~keeper_name in
  check bool "the posted row remains in the timeline" true
    (List.exists (fun (r : Keeper_chat_store.chat_message) -> !posted = Some r.content) rows);
  check bool "dashboard can still answer" true
    (Keeper_ask_store.settled ~base_path ~keeper_name ~ask_id = Some Open)
;;

let test_slack_control_recovery_respects_authority_and_rate_limits () =
  let check_failure ~revoke error =
    let allowed = ref true and sent = ref 0 and notices = ref 0 in
    let removed =
      Keeper_ask_slack_message.retire_controls
        ~edit:(fun ~channel_id:_ ~ts:_ ~text:_ ~blocks:_ -> incr sent; Error error)
        ~token:"test" ~authorize:(fun () -> !allowed)
        ~channel_id:"D0ALPHA1" ~ts:"1765960001.000400" ~body:"question" ~notice:"status"
        ~on_failure:(fun () -> incr notices; if revoke then allowed := false) ()
    in
    check bool "no confirmed removal" false removed;
    check int "no further request" 1 !sent;
    check int "one private notice" 1 !notices
  in
  check_failure ~revoke:true (Slack_rest_client.refusal_of_code "invalid_blocks");
  check_failure ~revoke:false
    (Slack_rest_client.Http_status { code = Slack_rest_client.http_too_many_requests; body = "" })
;;

let test_slack_owner_submission_uses_the_posted_message () =
  with_slack_owner @@ fun clock config fixture _link ->
  let module Server_slack_gateway_app = Server_slack_gateway_app in
  let module Server_slack_in_process_gateway = Server_slack_in_process_gateway in
  let module Gw = Slack_gateway_state in
  let open Yojson.Safe.Util in
  let base_path = config.Workspace.base_path and keeper_name = "alpha" in
  let ask_id =
    ask_result_in_turn ~config ~keeper_name ~questions:[ deploy_question ~mode:"multi" ]
      ~continuation_channel:(registered_thread fixture) ~turn_kind:Turn_record.Direct ()
    |> member "ask_id" |> to_string
  in
  let message_id = "1765960001.000200" in
  let sent = ref None in
  let result = replay_held_question ~config
      ~slack_send:(fun ~thread_ts ~channel ~content:_ ~blocks ~mention_user_ids:_ ->
        sent := Some (channel, thread_ts, blocks);
        Ok (Some message_id)) () in
  check bool "posted with a receipt" true (result.disposition = Tool_result.Completed ());
  let channel, thread_ts, blocks = Option.get !sent in
  let row = List.nth blocks 1 in
  let block_id = member "block_id" row in
  let menu, button = match member "elements" row |> to_list with
    | [ menu; button ] -> menu, button
    | _ -> fail "missing multi-select and submit"
  in
  let action = `Assoc (("block_id", block_id) :: to_assoc button) in
  let edits = ref [] and notices = ref [] in
  Eio.Switch.run @@ fun sw ->
  let ingress = Connector_ingress_lane.create ~sw ~on_failure:(fun _ -> fail "ingress failed") () in
  let context_cache = Slack_context_cache.create ~max_entries:1 () in
  let app : Server_slack_gateway_app.gateway_app = { keeper_name; team_id = "T1"; bot_token = "test-bot-token" } in
  let event ~ts selected =
    let state = `Assoc [ "values", `Assoc [ to_string block_id,
      `Assoc [ to_string (member "action_id" menu),
        `Assoc [ "type", member "type" menu; "selected_options", `List selected ] ] ] ] in
    Gw.decode_interactive (`Assoc
      [ "type", `String "block_actions"; "team", `Assoc [ "id", `String app.team_id ]
      ; "user", `Assoc [ "id", `String "U1"; "team_id", `String "T1" ]
      ; "container", `Assoc [ "type", `String "message"; "channel_id", `String channel
                            ; "message_ts", `String ts ]
      ; "message", `Assoc [ "user", `String "UALPHABOT"; "ts", `String ts; "blocks", `List blocks
                          ; "thread_ts", `String (Option.get thread_ts) ]
      ; "actions", `List [ action ]; "state", state ])
  in
  let broken_ui = ref false and recovered = ref [] in
  let last_notice_authority = ref None in
  let submit ~ts selected =
    Server_slack_in_process_gateway.For_testing.submit_event ~app ~bot_user_id:"UALPHABOT" ~context_cache
      ~edit_message:(fun ~channel_id ~ts ~text ~blocks ->
        edits := (channel_id, ts, Slack_ask_choice.first_action_id (`List blocks)) :: !edits;
        if !broken_ui && blocks <> [] then Error "edit unavailable"
        else (
          if !broken_ui then recovered := text :: !recovered;
          Ok ()))
      ~post_ephemeral:(fun ~authorize ~channel_id ~user_id ?thread_ts ~text () ->
        last_notice_authority := Some authorize;
        if authorize () then notices := (channel_id, user_id, thread_ts, text) :: !notices;
        if !broken_ui then failwith "private notice unavailable";
        Ok ())
      ingress ~dispatch_for_delivery:(fun _ -> fail "the submission started a new chat")
      ~clock ~base_dir:base_path (event ~ts selected)
  in
  let options = member "options" menu |> to_list in
  let attempts = ref 0 in
  let failed_after_ack host =
    let after_ack = Server_slack_in_process_gateway.For_testing.after_question_ack
        ~app ~clock ~bot_user_id:(Some "UALPHABOT")
        ~post_ephemeral:(fun ~authorize ~channel_id ~user_id ?thread_ts ~text () ->
          if authorize () then notices := (channel_id, user_id, thread_ts, text) :: !notices;
          Ok ())
        (fun _ -> incr attempts; host ()) in
    check bool "an acknowledged click cannot be requested again" true
      (after_ack (event ~ts:message_id options) = Ok (Gw.Intentionally_ignored Gw.Observational_event));
    check bool "only the presser receives a neutral status" true
      (!notices = [ channel, "U1", thread_ts, Keeper_ask_interaction.notice Unconfirmed ]);
    notices := []
  in
  failed_after_ack (fun () -> failwith "private host diagnostic");
  failed_after_ack (fun () -> Error (Gw.Retryable_refusal "private diagnostic"));
  check int "exactly one host attempt per click" 2 !attempts;
  let refused ~ts selected outcome =
    check bool "no answer committed" true
      (submit ~ts selected = Ok (Gw.Intentionally_ignored Gw.Observational_event));
    check bool "private refusal to the owner" true
      (!notices = [ channel, "U1", thread_ts, Keeper_ask_interaction.notice outcome ]);
    notices := [];
    check bool "the message is unchanged" true (!edits = []);
    check int "no wake" 0 (List.length (pending_asks ~base_path ~keeper_name))
  in
  refused ~ts:"1765960001.000300" options Not_this_message;
  refused ~ts:message_id [] Invalid_answer;
  (* The socket already acknowledged the click. During an account outage
     only the presser should learn that this attempt saved no answer. *)
  let retry_authority =
    Masc_test_rbac_fixture.with_unreadable_zone (fun () ->
      refused ~ts:message_id options Retry;
      check int "a retry leaves the question open" 1
        (Keeper_ask_store.open_ask_count ~base_path ~keeper_name);
      Option.get !last_notice_authority)
  in
  broken_ui := true;
  check bool "a failed edit and notice cannot undo the answer" true
    (submit ~ts:message_id options = Ok Gw.Durable_accepted);
  check bool "one compact edit, no second notice or answer" true
    (!edits = [ channel, message_id, None; channel, message_id, None ]
     && !notices = [ channel, "U1", thread_ts, Keeper_ask_interaction.notice Recorded ]
     && !recovered = [ Keeper_ask_interaction.notice Recorded ]);
  broken_ui := false;
  edits := [];
  notices := [];
  check bool "a repeated click only closes the UI" true
    (submit ~ts:message_id options = Ok (Gw.Intentionally_ignored Gw.Observational_event));
  check bool "controls removed only from the original message" true
    (!edits = [ channel, message_id, None ] && !notices = []);
  check int "one wake" 1 (List.length (pending_asks ~base_path ~keeper_name));
  (match Keeper_ask_store.settled ~base_path ~keeper_name ~ask_id with
  | Some (Answered_by { answers = [ { response = Chose { choice_ids }; _ } ]; responder; _ }) ->
    check (list string) "both choices" [ "c1"; "c2" ] choice_ids;
    check (option string) "the registered owner" (Some "U1") responder.actor_id
  | _ -> fail "the answer was not persisted");
  with_slack_app ~team_id:"T2" ~keeper_name (fun () ->
    check bool "a new installation cannot send the old retry" false (retry_authority ()))
;;

let test_a_question_slack_cannot_show_is_still_recorded () =
  with_persistence @@ fun config ensure_keeper ->
  ensure_keeper "alpha";
  ignore (Masc_test_deps.init_unified_tool_registry ());
  let base_path = config.Workspace.base_path in
  holding_every_post config @@ fun () ->
  let open Yojson.Safe.Util in
  let outcome =
    ask_result_in_turn ~config ~keeper_name:"alpha" ~continuation_channel:(slack_thread ()) ()
    |> member "slack_post" in
  check string "the Keeper hears that nothing was posted" "not_posted"
    (outcome |> member "state" |> to_string);
  check bool "and why" true (outcome |> member "detail" |> to_string |> String.trim <> "");
  check int "no one is asked to approve a post that cannot go" 0
    (List.length (pending_posts ~base_path));
  check int "the question is on record" 1
    (Keeper_ask_store.open_ask_count ~base_path ~keeper_name:"alpha")
;;

let test_a_question_asked_elsewhere_is_not_posted () =
  with_persistence @@ fun config ensure_keeper ->
  ensure_keeper "alpha";
  ignore (Masc_test_deps.init_unified_tool_registry ());
  holding_every_post config @@ fun () ->
  with_slack_app ~keeper_name:"alpha" @@ fun () ->
  List.iter (fun turn_kind ->
      List.iter (fun (asked_from, continuation_channel) ->
          let result =
            ask_result_in_turn ~config ~keeper_name:"alpha" ?continuation_channel ~turn_kind () in
          check bool (asked_from ^ ": no Slack post") true
            (Yojson.Safe.Util.member "slack_post" result = `Null);
          check bool (asked_from ^ ": no Discord post") true
            (Yojson.Safe.Util.member "discord_post" result = `Null))
        [ "a turn with no channel", None
        ; "a dashboard turn"
          , Some (Keeper_continuation_channel.dashboard ~thread_id:"dashboard-thread" |> Result.get_ok)
        ])
    [ Turn_record.Direct; Turn_record.Autonomous ];
  check int "no post waits" 0 (List.length (pending_posts ~base_path:config.Workspace.base_path))
;;

(* A Discord conversation that asked: a reply to the message that led to the
   question, in a channel bound to the asking Keeper. *)
let discord_channel_id = "123456789012345678"
let discord_asker = "623456789012345678"
let discord_message = "400000000000000001"

let discord_conversation () =
  Keeper_continuation_channel.discord ~guild_id:(Some "523456789012345678")
    ~channel_id:discord_channel_id ~parent_channel_id:None ~thread_id:None
    ~reply_to_message_id:discord_message ~user_id:discord_asker ()
  |> Result.get_ok
;;

let with_discord_binding config f =
  let base_path = config.Workspace.base_path in
  Masc_test_deps.with_workspace base_path @@ fun () ->
  let dir = Common.connector_state_dir_of_base ~base_path Common.Connector_discord in
  Fs_compat.mkdir_p dir;
  Fs_compat.save_file (Filename.concat dir Common.connector_bindings_filename)
    (Yojson.Safe.to_string
       (Channel_gate_discord_binding.encode
          [ { Channel_gate_discord_binding.target = Channel discord_channel_id
            ; keeper_name = "alpha"
            ; stance = Channel_gate_discord_binding.default_stance
            } ]));
  f ()
;;

(* A trigger-passed Discord chat turn records its conversation and the person
   who called the Keeper; the operator's answer on the dashboard wakes a turn
   in that channel. *)
let test_an_answer_returns_to_the_discord_conversation_that_asked () =
  with_persistence @@ fun config ensure_keeper ->
  ensure_keeper "alpha";
  ignore (Masc_test_deps.init_unified_tool_registry ());
  let base_path = config.Workspace.base_path in
  Masc_test_deps.with_workspace base_path @@ fun () ->
  let conversation = discord_conversation () in
  let ask_id =
    ask_in_turn ~config ~keeper_name:"alpha" ~continuation_channel:conversation
      ~turn_kind:Turn_record.Direct () in
  let row = ask_status_row ~config ~keeper_name:"alpha" ~ask_id in
  check bool "the status names the Discord conversation" true
    (Yojson.Safe.equal (Yojson.Safe.Util.member "continuation" row)
       (Keeper_continuation_channel.to_yojson conversation));
  check bool "and the person who called the Keeper" true
    (Yojson.Safe.equal (Yojson.Safe.Util.member "discord_origin" row)
       (Discord_ask_origin.to_yojson (Discord_ask_origin.Triggered_by discord_asker)));
  match channel_after_answer ~base_path ~keeper_name:"alpha" ~ask_id with
  | None -> fail "the woken turn has no channel"
  | Some channel ->
    check bool "the woken turn is in the Discord channel that asked" true
      (Keeper_continuation_channel.same_route channel conversation);
    check bool "and hears how to post there" true
      (String_util.contains_substring
         (Keeper_wake_reply_delivery.render
            ~origin_channel:
              (Some (Keeper_wake_reply_delivery.origin ~keeper_name:"alpha" channel)))
         "keeper_surface_post with surface discord")
;;

(* A turn the event queue woke was not called by anyone in Discord, and a
   turn whose kind the run never set names no one: that question is refused
   rather than recorded with a guessed origin. *)
let test_a_woken_turn_asks_in_discord_for_no_one () =
  with_persistence @@ fun config ensure_keeper ->
  ensure_keeper "alpha";
  ignore (Masc_test_deps.init_unified_tool_registry ());
  let base_path = config.Workspace.base_path in
  Masc_test_deps.with_workspace base_path @@ fun () ->
  let ask_id =
    ask_in_turn ~config ~keeper_name:"alpha" ~continuation_channel:(discord_conversation ())
      ~turn_kind:Turn_record.Autonomous () in
  check bool "a woken turn's question names no one" true
    (Yojson.Safe.equal
       (Yojson.Safe.Util.member "discord_origin" (ask_status_row ~config ~keeper_name:"alpha" ~ask_id))
       (Discord_ask_origin.to_yojson Discord_ask_origin.Not_triggered));
  let unknown =
    ask_call_in_turn ~config ~keeper_name:"alpha" ~continuation_channel:(discord_conversation ()) () in
  check bool "a turn of unknown kind cannot ask in Discord" false (Tool_result.is_success unknown);
  check int "only the woken turn's question is on record" 1
    (Keeper_ask_store.open_ask_count ~base_path ~keeper_name:"alpha")
;;

(* masc posts the question, not the Keeper. With every post held for an
   operator, it waits in the question-post form: the approval carries the
   question's id, and nothing was sent. The approval reads back as a question
   post with the same text. *)
let test_a_question_asked_in_discord_goes_to_that_channel_through_the_gate () =
  with_persistence @@ fun config ensure_keeper ->
  ensure_keeper "alpha";
  ignore (Masc_test_deps.init_unified_tool_registry ());
  let base_path = config.Workspace.base_path in
  holding_every_post config @@ fun () ->
  with_discord_binding config @@ fun () ->
  let open Yojson.Safe.Util in
  let result =
    ask_result_in_turn ~config ~keeper_name:"alpha" ~continuation_channel:(discord_conversation ())
      ~turn_kind:Turn_record.Direct () in
  let ask_id = result |> member "ask_id" |> to_string in
  let outcome = member "discord_post" result in
  if member "state" outcome <> `String "waiting_for_approval" then
    fail ("the post does not wait for an operator: " ^ Yojson.Safe.to_string outcome);
  check bool "and for which approval" true (member "approval_id" outcome <> `Null);
  check bool "the Slack field stays out" true (member "slack_post" result = `Null);
  let text = "**deploy**\n\nDeploy now?\n\n- yes\n- no" in
  (match pending_posts ~base_path with
   | [ input ] ->
     check string "to the conversation that asked" discord_channel_id
       (input |> member "channel_id" |> to_string);
     check string "as a reply to the message that led to it" discord_message
       (input |> member "reply_to_message_id" |> to_string);
     check string "the question as it was recorded" text (input |> member "content" |> to_string);
     check int "Components V2 in the reviewed request" Discord_question.components_v2 (member "flags" input |> to_int);
     check bool "buttons accompany the question" true (List.length (member "components" input |> to_list) > 1);
     check string "marked as that question's post" ask_id (input |> member "ask_id" |> to_string);
     check bool "naming no one" true (input |> member "mention_user_ids" = `List []);
     (match Keeper_connector_post_replay.connector_post_replay_of_gate_input input with
      | Ok (Keeper_connector_post_replay.Replay_discord_ask_post replay) ->
        check string "the approval reads back as that question's post" ask_id replay.ask_id;
        check string "with the same text" text replay.content;
        check (option string) "and the same reply" (Some discord_message) replay.reply_to_message_id
      | Ok
          ( Keeper_connector_post_replay.Replay_native_post _
          | Keeper_connector_post_replay.Replay_discord_post _
          | Keeper_connector_post_replay.Replay_slack_post _ ) ->
        fail "the approval reads back as a Keeper's own post"
      | Error detail -> fail detail)
   | inputs -> fail (Printf.sprintf "expected one held post, got %d" (List.length inputs)));
  check int "the question is open meanwhile" 1
    (Keeper_ask_store.open_ask_count ~base_path ~keeper_name:"alpha")
;;

let discord_click ~components ~message_id ~guild ~actor ~interaction_id ~index:position =
  let open Yojson.Safe.Util in
  let buttons = List.nth (to_list components) 1 |> member "components" |> to_list in
  let button = List.nth buttons position in
  `Assoc [
    "type", `Int 3; "guild_id", `String guild; "channel_id", `String discord_channel_id
  ; "id", `String interaction_id; "application_id", `String "555"; "token", `String "fixture"
  ; "member", `Assoc [ "user", `Assoc [ "id", `String actor ] ]
  ; "data", `Assoc [ "component_type", member "type" button; "custom_id", member "custom_id" button ]
  ; "message", `Assoc [ "id", `String message_id; "channel_id", `String discord_channel_id
                      ; "author", `Assoc [ "id", `String "333" ]; "components", components ] ]
;;

let test_discord_click_has_one_author_and_one_answer () =
  with_persistence @@ fun config ensure_keeper ->
  let keeper_name = "alpha" in
  ensure_keeper keeper_name;
  ignore (Masc_test_deps.init_unified_tool_registry ());
  let base_path = config.Workspace.base_path in
  holding_every_post config @@ fun () ->
  with_discord_binding config @@ fun () ->
  let ask_id = ask_in_turn ~config ~keeper_name ~continuation_channel:(discord_conversation ())
    ~turn_kind:Turn_record.Direct () in
  let input = List.hd (pending_posts ~base_path) in
  let components = Yojson.Safe.Util.member "components" input in
  let message_id = "7777" in
  let submit ?(guild = "523456789012345678") ?(bound = fun () -> Ok true) actor =
    let payload = discord_click ~components ~message_id ~guild ~actor ~interaction_id:"8001" ~index:0 in
    match Discord_question.parse ~bot_user_id:"333" payload with
    | Some (Defer s) -> Keeper_ask_interaction.discord ~base_path ~keeper_name ~bound ~now:200. s
    | _ -> fail "message not recognized"
  in
  check bool "unposted" true (submit discord_asker = Not_this_message);
  Keeper_ask_store.remember_delivery ~base_path ~keeper_name ~ask_id ~message_id |> Result.get_ok;
  check bool "not the opener" true (submit "999" = Not_authorized);
  check bool "different guild" true (submit ~guild:"999" discord_asker = Not_this_message);
  let rebound next =
    let state = ref (Ok true) in
    let bound () = let previous = !state in state := next; previous in
    submit ~bound discord_asker
  in
  check bool "rebound while waiting for intake" true (rebound (Ok false) = Not_this_message);
  check bool "lost binding while waiting for intake" true (rebound (Error ()) = Retry);
  check int "a stale route cannot answer" 1
    (Keeper_ask_store.open_ask_count ~base_path ~keeper_name);
  check int "no premature pointer" 0 (List.length (pending_asks ~base_path ~keeper_name));
  check bool "accepted" true (submit discord_asker = Recorded);
  check bool "repeat" true (submit discord_asker = Already_answered);
  check int "canonical pointer" 1 (List.length (pending_asks ~base_path ~keeper_name));
  match Keeper_ask_store.settled ~base_path ~keeper_name ~ask_id with
  | Some (Answered_by { responder; _ }) ->
    check (option string) "opener" (Some discord_asker) responder.actor_id
  | _ -> fail "no canonical answer"
;;

let test_discord_ack_loss_and_overlapping_answers () =
  with_persistence @@ fun config ensure_keeper ->
  let base_path = config.Workspace.base_path and keeper_name = "alpha" in
  ensure_keeper keeper_name;
  with_discord_binding config @@ fun () ->
  let ask_id = "discord-overlap" and message_id = "7777" in
  let ask = Keeper_ask.ask ~ask_id ~keeper_name ~asked_at:100.
      ~questions:[question ~id:"q1" ~header:"deploy" ~choices:[
        choice ~id:"c1" ~label:"yes"; choice ~id:"c2" ~label:"no"]]
      ~continuation:(discord_conversation ()) ~discord_origin:(Triggered_by discord_asker) ()
    |> Result.get_ok in
  Keeper_ask_store.record_ask ~base_path ask |> Result.get_ok;
  Keeper_ask_store.remember_delivery ~base_path ~keeper_name ~ask_id ~message_id |> Result.get_ok;
  let components =
    match Keeper_ask_discord_message.interactive ~redaction:Keeper_secret_redaction.empty ask with
    | Some message -> `List (Discord_question.components message)
    | None -> fail "Discord did not offer the recorded choices"
  in
  let click interaction_id index =
    discord_click ~components ~message_id ~guild:"523456789012345678" ~actor:discord_asker
      ~interaction_id ~index
    |> Discord_interaction.receive ~application_id:"555" ~bot_user_id:"333" |> Option.get
  in
  let acknowledge = Discord_interaction.For_testing.acknowledge in
  let lost = click "8001" 0 and sent = ref [] in
  let send body = sent := body :: !sent; Error "connection lost after callback" in
  check bool "a lost ACK returns no submission" true (acknowledge ~send lost = Unconfirmed);
  check bool "the defer callback was sent once" true (!sent = [`Assoc ["type", `Int 6]]);
  check bool "an already acknowledged response cannot confirm the lost callback" true
    (acknowledge ~send:(fun _ -> Ok (400, {|{"code":40060}|})) lost = Unconfirmed);
  check int "no pointer without a confirmed callback" 0 (List.length (pending_asks ~base_path ~keeper_name));
  let submit ~now ~bound interaction =
    match acknowledge ~send:(fun _ -> Ok (204, "")) interaction with
    | Deferred submission -> Keeper_ask_interaction.discord ~base_path ~keeper_name ~bound ~now submission
    | Complete | Unconfirmed -> fail "the click was not deferred"
  in
  (* [bound] runs after reading the question, before acquiring the queue
     owner lock. Hold the first reader's open snapshot until a different
     click has committed its choice, then let it contend with stale data. *)
  let reading, entered = Eio.Promise.create () and committed, release = Eio.Promise.create () in
  let first () =
    let bound () =
      if not (Eio.Promise.is_resolved reading) then Eio.Promise.resolve entered ();
      Eio.Promise.await committed;
      Ok true
    in
    let result = submit ~now:200. ~bound (click "8002" 0) in
    if not (Eio.Promise.is_resolved reading) then fail "first reader did not enter validation";
    result
  in
  let second () =
    Eio.Promise.await reading;
    check int "both clicks see the open question" 1 (Keeper_ask_store.open_ask_count ~base_path ~keeper_name);
    let result = submit ~now:201. ~bound:(fun () -> Ok true) (click "8003" 1) in
    Eio.Promise.resolve release ();
    result
  in
  let late, winner = Eio.Fiber.pair first second in
  check bool "only the second click commits" true (winner = Recorded && late = Already_answered);
  check (list string) "one durable wake for the original question" [ask_id]
    (List.map (fun (_, (p : Keeper_event_queue.ask_answered)) -> p.ask_id)
       (pending_asks ~base_path ~keeper_name));
  (* The folded view hides a second terminal entry. Check the log itself. *)
  let answer_rows =
    In_channel.with_open_bin (Keeper_ask_store.log_path ~base_path ~keeper_name) In_channel.input_lines
    |> List.filter_map (fun row ->
      match Keeper_ask.event_of_json (Yojson.Safe.from_string row) with
      | Ok (Answered { ask_id; _ }) -> Some ask_id
      | Ok (Asked _ | Withdrawn _) -> None
      | Error detail -> fail detail)
  in
  check (list string) "no duplicate terminal entry" [ask_id] answer_rows;
  match Keeper_ask_store.settled ~base_path ~keeper_name ~ask_id with
  | Some (Answered_by { answers = [{ response = Chose { choice_ids }; _ }]; answered_at; _ }) ->
    check (list string) "the late click cannot replace the choice" ["c2"] choice_ids;
    check (float 0.) "the winning submission time survives" 201. answered_at
  | _ -> fail "the competing answers were not settled"
;;

let test_a_question_discord_cannot_show_is_still_recorded () =
  with_persistence @@ fun config ensure_keeper ->
  ensure_keeper "alpha";
  ignore (Masc_test_deps.init_unified_tool_registry ());
  let base_path = config.Workspace.base_path in
  holding_every_post config @@ fun () ->
  Masc_test_deps.with_workspace base_path @@ fun () ->
  let open Yojson.Safe.Util in
  let outcome =
    ask_result_in_turn ~config ~keeper_name:"alpha" ~continuation_channel:(discord_conversation ())
      ~turn_kind:Turn_record.Direct ()
    |> member "discord_post" in
  check string "the Keeper hears that nothing was posted" "not_posted"
    (outcome |> member "state" |> to_string);
  check bool "and why" true (outcome |> member "detail" |> to_string |> String.trim <> "");
  check int "no one is asked to approve a post that cannot go" 0
    (List.length (pending_posts ~base_path));
  check int "the question is on record" 1
    (Keeper_ask_store.open_ask_count ~base_path ~keeper_name:"alpha")
;;

let test_the_message_shows_the_whole_question () =
  let choice ?description choice_id label =
    Keeper_ask.choice ~choice_id ~label ?description () |> Result.get_ok in
  let question ~question_id ~header ~prompt ~choices ~mode =
    Keeper_ask.question ~question_id ~header ~prompt ~choices ~mode
      ~free_text:(Keeper_ask.Free_text_allowed { hint = None }) |> Result.get_ok in
  let ask =
    Keeper_ask.ask ~ask_id:"ask-text" ~keeper_name:"alpha" ~context:"배포 창이 18시에 닫혀요."
      ~questions:
        [ question ~question_id:"q1" ~header:"배포" ~prompt:"어디에 올릴까요?" ~mode:Keeper_ask.Multi
            ~choices:[ choice "c1" "스테이징" ~description:"되돌리기 쉬워요"; choice "c2" "운영" ]
        ; question ~question_id:"q2" ~header:"이유" ~prompt:"왜요?" ~mode:Keeper_ask.Single ~choices:[]
        ]
      ~continuation:(slack_thread ()) ~asked_at:100. () |> Result.get_ok in
  check string "context, every question and every choice"
    "질문이 있어요. 대시보드에서 답해 주세요.\n\n배포 창이 18시에 닫혀요.\n\n**배포**\n\n어디에 올릴까요?\n\n\
     - 스테이징 — 되돌리기 쉬워요\n- 운영\n- (여러 개를 고를 수 있어요)\n\n**이유**\n\n왜요?"
    (Keeper_ask_slack_message.text ask)
;;

let test_the_keeper_hears_what_became_of_the_post () =
  let state execution =
    Keeper_ask_slack_message.outcome_json execution
    |> Yojson.Safe.Util.member "state" |> Yojson.Safe.Util.to_string in
  let failed effect_disposition =
    Keeper_tool_execution.failure ~class_:Tool_result.Runtime_failure ~effect_disposition "why" in
  check string "sent" "posted" (state (Keeper_tool_execution.success "{}"));
  check string "refused before sending" "not_posted" (state (failed Tool_result.Proven_pre_effect));
  check string "sent, then the chat row failed" "posted" (state (failed Tool_result.Proven_post_effect));
  check string "no answer from Slack" "unconfirmed" (state (failed Tool_result.Effect_outcome_unknown))
;;

let queue_snapshot_path ~base_path ~keeper_name =
  Filename.concat
    (Filename.concat (Common.keepers_runtime_dir_of_base ~base_path) keeper_name)
    Keeper_event_queue_persistence.snapshot_filename
;;

let test_an_answer_commits_its_pointer_with_it () =
  with_persistence @@ fun config ensure_keeper ->
  let base_path = config.Workspace.base_path in
  ensure_keeper "alpha";
  let ask = record_open_ask ~base_path ~keeper_name:"alpha" ~ask_id:"admitted-answer" () in
  (match answer_as_the_route ~base_path ~keeper_name:"alpha" ~ask_id:ask.ask_id ~now:200. with
   | Ok _ -> ()
   | Error failure -> fail (refusal_text failure));
  (match pending_asks ~base_path ~keeper_name:"alpha" with
   | [ source, payload ] ->
     check string "the pointer is keyed by the question" ("keeper-ask:" ^ ask.ask_id) source.post_id;
     check string "the pointer names the ask" ask.ask_id payload.Keeper_event_queue.ask_id;
     check bool "the pointer keeps the ask's continuation" true
       (Keeper_continuation_channel.same_conversation payload.channel ask.continuation)
   | _ -> fail "the recorded answer has no single pointer");
  match Keeper_ask_store.settled ~base_path ~keeper_name:"alpha" ~ask_id:ask.ask_id with
  | Some (Keeper_ask.Answered_by { answered_at; _ }) ->
    check (float 0.) "the answer is recorded" 200. answered_at
  | Some (Keeper_ask.Open | Keeper_ask.Withdrawn_because _) | None ->
    fail "the answer was not recorded"
;;

let test_a_shutdown_hold_records_no_answer () =
  with_persistence @@ fun config ensure_keeper ->
  let base_path = config.Workspace.base_path in
  ensure_keeper "alpha";
  let ask = record_open_ask ~base_path ~keeper_name:"alpha" ~ask_id:"held-answer" () in
  let operation_id = Keeper_shutdown_types.Operation_id.generate () in
  ignore (Keeper_shutdown_intake_fence.begin_shutdown ~base_path ~keeper_name:"alpha" ~operation_id);
  Fun.protect ~finally:(fun () ->
      ignore (Keeper_shutdown_intake_fence.rollback_shutdown ~base_path ~keeper_name:"alpha" ~operation_id))
    (fun () ->
      match answer_as_the_route ~base_path ~keeper_name:"alpha" ~ask_id:ask.ask_id ~now:200. with
      | Error (Wake.Keeper_intake_held held_by as failure) ->
        check bool "the refusal names the shutdown that holds the intake" true
          (Keeper_shutdown_types.Operation_id.equal operation_id held_by);
        let status, body =
          Server_routes_http_keeper_asks.ask_answer_refusal_response ~ask_id:ask.ask_id failure in
        let open Yojson.Safe.Util in
        check bool "the route answers HTTP503" true (status = `Service_unavailable);
        check string "the route names the shutdown state" "keeper_shutting_down"
          (body |> member "state" |> to_string);
        check bool "the route says nothing was recorded" false (body |> member "recorded" |> to_bool)
      | Error failure -> fail (refusal_text failure)
      | Ok _ -> fail "an answer was recorded while a shutdown held the intake");
  check int "the question stays open" 1 (Keeper_ask_store.open_ask_count ~base_path ~keeper_name:"alpha");
  check int "no pointer was admitted" 0 (List.length (pending_asks ~base_path ~keeper_name:"alpha"))
;;

let test_a_queue_failure_records_no_answer () =
  with_persistence @@ fun config ensure_keeper ->
  let base_path = config.Workspace.base_path in
  ensure_keeper "alpha";
  let ask = record_open_ask ~base_path ~keeper_name:"alpha" ~ask_id:"unqueued-answer" () in
  let queue_path = queue_snapshot_path ~base_path ~keeper_name:"alpha" in
  Fs_compat.mkdir_p (Filename.dirname queue_path);
  Fs_compat.save_file queue_path "invalid queue snapshot";
  (match answer_as_the_route ~base_path ~keeper_name:"alpha" ~ask_id:ask.ask_id ~now:200. with
   | Error (Wake.Answer_refused (Keeper_ask_store.Admission_failed _) as failure) ->
     let status, body =
       Server_routes_http_keeper_asks.ask_answer_refusal_response ~ask_id:ask.ask_id failure
     in
     check bool "admission failure remains a server error" true (status = `Internal_server_error);
     let open Yojson.Safe.Util in
     check string "the refusal identifies this Ask" ask.ask_id (body |> member "ask_id" |> to_string);
     check bool "admission did not record the answer" false (body |> member "recorded" |> to_bool);
     check string "the admission reason is preserved" (refusal_text failure)
       (body |> member "error" |> to_string)
   | Error failure -> fail (refusal_text failure)
   | Ok _ -> fail "an answer was recorded without its pointer");
  check int "the question stays open" 1 (Keeper_ask_store.open_ask_count ~base_path ~keeper_name:"alpha");
  Unix.unlink queue_path;
  (match answer_as_the_route ~base_path ~keeper_name:"alpha" ~ask_id:ask.ask_id ~now:210. with
   | Ok _ -> ()
   | Error failure -> fail (refusal_text failure));
  check int "the operator's retry admits one pointer" 1
    (List.length (pending_asks ~base_path ~keeper_name:"alpha"))
;;

let test_a_consumed_answer_admits_no_second_pointer () =
  with_persistence @@ fun config ensure_keeper ->
  let base_path = config.Workspace.base_path in
  ensure_keeper "alpha";
  let ask = record_open_ask ~base_path ~keeper_name:"alpha" ~ask_id:"consumed-answer" () in
  (match answer_as_the_route ~base_path ~keeper_name:"alpha" ~ask_id:ask.ask_id ~now:200. with
   | Ok _ -> ()
   | Error failure -> fail (refusal_text failure));
  let source = match pending_asks ~base_path ~keeper_name:"alpha" with
    | [ source, _ ] -> source
    | _ -> fail "the recorded answer has no single pointer" in
  terminalize_answer ~base_path ~keeper_name:"alpha" source;
  check int "the pointer was consumed" 0 (List.length (pending_asks ~base_path ~keeper_name:"alpha"));
  (match answer_as_the_route ~base_path ~keeper_name:"alpha" ~ask_id:ask.ask_id ~now:400. with
   | Error (Wake.Answer_refused (Keeper_ask_store.Already_answered { answered_at; _ })) ->
     check (float 0.) "the first answer stands" 200. answered_at
   | Error failure -> fail (refusal_text failure)
   | Ok _ -> fail "a second answer was recorded");
  check int "a consumed answer is not delivered again" 0
    (List.length (pending_asks ~base_path ~keeper_name:"alpha"))
;;

let test_original_question_input_uses_canonical_store_and_keeps_unlinked_state () =
  with_persistence @@ fun config ensure_keeper ->
  let base_path = config.Workspace.base_path and keeper_name = "alpha" in
  ensure_keeper keeper_name;
  let chosen = Keeper_ask.choice ~choice_id:"choice-original" ~label:"원래 선택지"
      ~description:"ORIGINAL_CHOICE_DETAIL\n기존 작업의 결정" () |> Result.get_ok in
  let multi = Keeper_ask.question ~question_id:"choice-question" ~header:"same header"
      ~prompt:"ORIGINAL_CHOICE_PROMPT: 원래 작업에서 어느 선택지를 고를까요?"
      ~choices:[chosen;choice ~id:"other-choice" ~label:"다른 선택지"]
      ~mode:Keeper_ask.Multi ~free_text:Keeper_ask.Choices_only |> Result.get_ok in
  let full_prompt = String.concat "\n" (List.init 25 (fun _ -> "원래 질문의 긴 설명")) ^ "\nORIGINAL_PROMPT_TAIL" in
  let written = Keeper_ask.question ~question_id:"written-question" ~header:"same header"
      ~prompt:full_prompt ~choices:[] ~mode:Keeper_ask.Single
      ~free_text:(Keeper_ask.Free_text_allowed {hint=Some "ORIGINAL_WRITING_HINT"}) |> Result.get_ok in
  let skipped = question ~id:"skipped-question" ~header:"decline"
      ~choices:[choice ~id:"unused" ~label:"not selected"] in
  let ask = Keeper_ask.ask ~ask_id:"canonical-original-context" ~keeper_name
      ~questions:[multi;written;skipped] ~context:"ORIGINAL_ASK_PURPOSE\n원래 이유 전체"
      ~task_id:"task-101" ~goal_id:"goal-original" ~source_turn_ref:(Ids.Turn_ref.make ~trace_id:"original-asking-trace" ~absolute_turn:17)
      ~continuation:(Keeper_continuation_channel.unrouted "original context fixture")
      ~asked_at:100. () |> Result.get_ok in
  Keeper_ask_store.record_ask ~base_path ask |> Result.get_ok;
  let text = "CANONICAL_WRITTEN_ANSWER\nquote=\"원문\"\\tail" in
  Keeper_ask_store.answer ~admit:(fun _ -> Ok ()) ~base_path ~keeper_name ~ask_id:ask.ask_id
    ~submissions:[written.question_id,Keeper_ask.Wrote text;
      skipped.question_id,Keeper_ask.Skipped;
      multi.question_id,Keeper_ask.Chose {choice_ids=["other-choice";"choice-original"]}]
    ~responder ~now:200. |> Result.get_ok |> ignore;
  check bool "late losing answer is refused" true
    (Result.is_error (Keeper_ask_store.answer ~admit:(fun _ -> Ok ()) ~base_path ~keeper_name ~ask_id:ask.ask_id
      ~submissions:[written.question_id,Keeper_ask.Wrote "LOSING_ANSWER"] ~responder ~now:201.));
  let current = Keeper_id.Task_id.of_string "task-900" |> Result.get_ok in
  let current_meta = {meta with current_task_id=Some current} in
  let read_input ask_id = match Keeper_ask_store.rows_result ~base_path ~keeper_name with
    | Ok (Keeper_ask_store.Stored_rows rows) ->
        (match List.assoc ask_id rows with
         | original_ask,Keeper_ask.Answered_by {answers;responder;answered_at} ->
             Keeper_world_observation.pending_board_event_of_ask_answer
               ~meta:current_meta ~ask:original_ask ~answers ~responder ~answered_at
         | _,(Keeper_ask.Open | Keeper_ask.Withdrawn_because _) -> fail "canonical answer missing")
    | Ok Missing_log -> fail "canonical log missing"
    | Error error -> fail (Keeper_ask_store.read_error_to_string error) in
  let row = read_input ask.ask_id in
  let fields = Keeper_unified_prompt.For_testing.board_event_fields row in
  let origin = List.assoc "ask_origin" fields |> Yojson.Safe.from_string in
  let open Yojson.Safe.Util in
  check string "original Task is not current Task" "task-101" (origin |> member "task_id" |> to_string);
  check string "original Goal" "goal-original" (origin |> member "goal_id" |> to_string);
  check string "original asking execution" "original-asking-trace#17"
    (origin |> member "source_turn_ref" |> to_string);
  check string "original purpose remains complete" (Option.get ask.context) (origin |> member "context" |> to_string);
  check (float 0.) "canonical first answer time" 200. (origin |> member "answered_at" |> to_float);
  check string "canonical exact input identity"
    (Keeper_ask.answer_source_id ~ask_id:ask.ask_id ~answered_at:200. |> Option.get)
    (origin |> member "answer_source_id" |> to_string);
  let questions = List.assoc "questions" fields |> Yojson.Safe.from_string |> to_list in
  check string "complete original prompt tail survives canonical storage" full_prompt
    (List.nth questions 1 |> member "prompt" |> to_string);
  check string "choice description survives canonical storage" (Option.get chosen.description)
    (List.hd questions |> member "choices" |> to_list |> List.hd |> member "description" |> to_string);
  let answers = List.assoc "answers" fields |> Yojson.Safe.from_string |> to_list in
  check (list string) "exact per-question binding follows original question order"
    [multi.question_id;written.question_id;skipped.question_id]
    (List.map (fun value -> value |> member "question_id" |> to_string) answers);
  check (list string) "selected identities retain canonical selection order"
    ["other-choice";"choice-original"]
    (List.hd answers |> member "response" |> member "choice_ids" |> to_list |> List.map to_string);
  check string "canonical text wins over later submission" text
    (List.nth answers 1 |> member "response" |> member "text" |> to_string);
  check string "declined is not an empty written answer" "skipped"
    (List.nth answers 2 |> member "response" |> member "kind" |> to_string);
  check bool "display changes do not remint answer identity" true
    (Keeper_world_observation.same_board_event_identity row {row with title=Some "changed display";preview=Some "changed preview"});
  let unlinked = persist_answer ~base_path ~keeper_name ~ask_id:"canonical-unlinked" () |> fun ask -> read_input ask.ask_id in
  let unlinked = Keeper_unified_prompt.For_testing.board_event_fields unlinked
      |> List.assoc "ask_origin" |> Yojson.Safe.from_string in
  List.iter (fun key -> check bool "absent original binding stays explicit and unobserved" true
    (member key unlinked = `Null)) ["task_id";"goal_id";"source_turn_ref"];
  check int "input projection did not enqueue a wake" 0 (List.length (pending_asks ~base_path ~keeper_name))
;;

let test_already_answered_receipt_keeps_the_conflict () =
  let ask = ask_with [ question ~id:"q1" ~header:"deploy" ~choices:[ choice ~id:"c1" ~label:"yes" ] ] in
  let answers = answers_for ask [ "q1", Keeper_ask.Chose { choice_ids = [ "c1" ] } ] in
  let status, body = Server_routes_http_keeper_asks.ask_already_answered_response
      ~ask_id:ask.ask_id ~answers ~answered_at:200. in
  check bool "canonical answer remains HTTP409" true (status = `Conflict);
  let open Yojson.Safe.Util in
  check string "receipt uses exact ask id" ask.ask_id (body |> member "ask_id" |> to_string);
  check bool "canonical answer is recorded" true (body |> member "recorded" |> to_bool);
  check bool "no separate delivery claim" true (member "delivered" body = `Null);
  check string "canonical state is answered" "answered" (body |> member "state" |> to_string);
  check bool "no requesting losing actor is called winner" true (member "actor" body = `Null)
;;

let test_withdrawn_question_has_a_distinct_conflict_receipt () =
  with_persistence @@ fun config ensure_keeper ->
  let base_path = config.Workspace.base_path and keeper_name = "alpha" in
  ensure_keeper keeper_name;
  let ask = record_open_ask ~base_path ~keeper_name ~ask_id:"withdrawn-question" () in
  (match Keeper_ask_store.withdraw ~base_path ~keeper_name ~ask_id:ask.ask_id
           ~reason:"no longer needed" ~now:200. with
   | Ok () -> ()
   | Error failure -> fail (Keeper_ask_store.withdraw_failure_to_string failure));
  match answer_as_the_route ~base_path ~keeper_name ~ask_id:ask.ask_id ~now:201. with
  | Error failure ->
    let status, body =
      Server_routes_http_keeper_asks.ask_answer_refusal_response ~ask_id:ask.ask_id failure
    in
    let open Yojson.Safe.Util in
    check bool "withdrawal is HTTP409" true (status = `Conflict);
    check string "receipt uses exact ask id" ask.ask_id (body |> member "ask_id" |> to_string);
    check string "canonical state is withdrawn" "withdrawn" (body |> member "state" |> to_string);
    check bool "no answer was recorded" false (body |> member "recorded" |> to_bool);
    check (float 0.) "recorded withdrawal time" 200. (body |> member "withdrawn_at" |> to_float);
    check int "a withdrawn question admits no pointer" 0
      (List.length (pending_asks ~base_path ~keeper_name))
  | Ok _ -> fail "answer was recorded after the question was withdrawn"
;;

let test_followup_publishes_sources_before_join () =
  with_persistence @@ fun config ensure_keeper ->
  let base_path=config.Workspace.base_path and keeper_name="alpha" in
  ensure_keeper keeper_name;
  let task_id = match Workspace_task_create.add_task_with_result config ~created_by:keeper_name
      ~title:"original streamed Task" ~priority:3 ~description:"source delivery fixture" with
    | Ok created -> created.task_id
    | Error error -> fail (Workspace_task_create.add_task_error_to_string error) in
  let ask = persist_answer ~base_path ~keeper_name ~ask_id:"streamed-original" ~task_id () in
  let resolution = match Keeper_ask_store.rows_result ~base_path ~keeper_name with
    | Ok (Keeper_ask_store.Stored_rows rows) -> snd (List.assoc ask.ask_id rows)
    | Ok Missing_log | Error _ -> fail "stream source lost its canonical answer" in
  let task_ready,task_resolve = Eio.Promise.create () in
  let release,release_resolve = Eio.Promise.create () in
  let started = ref None and joined = ref false in
  let observed,_ = Eio.Fiber.pair
      (fun () ->
        let result = Wake.observe_followup ~base_path ~keeper_name ~ask ~resolution
            ~on_started:(fun identity ->
              check bool "one canonical answer capture starts the source stream" true (Option.is_none !started);
              started := Some identity)
            ~on_source:(fun identity source ->
              (match !started with
               | Some original -> check bool "every source retains the original answer" true
                   (original=identity)
               | None -> fail "source preceded canonical identity");
              match source with
              | Wake.Reaction_evidence _ -> Eio.Promise.await release
              | Tool_results _ -> ()
              | Linked_task (Wake.Task_observed value) ->
                check string "early Task belongs to the original question" task_id value.task_id;
                Eio.Promise.resolve task_resolve ()
              | Linked_task (Task_unlinked | Task_missing _ | Task_unavailable _) ->
                fail "original streamed Task was unavailable") () in
        joined := true;
        result)
      (fun () ->
        Eio.Promise.await task_ready;
        check bool "a usable Task source arrives before the aggregate settles" false !joined;
        Eio.Promise.resolve release_resolve ()) in
  check bool "all source readers still settle the aggregate" true (Result.is_ok observed);
  check int "streaming observations create no wake" 0 (List.length (pending_asks ~base_path ~keeper_name))
;;

let test_followup_reads_exact_source_without_waking () =
  with_persistence @@ fun config ensure_keeper ->
  let base_path = config.Workspace.base_path and keeper_name = "alpha" in
  ensure_keeper keeper_name;
  let ask = record_open_ask ~base_path ~keeper_name ~ask_id:"followup-original" () in
  (match answer_as_the_route ~base_path ~keeper_name ~ask_id:ask.ask_id ~now:200. with
   | Ok _ -> () | Error failure -> fail (refusal_text failure));
  let resolution = match Keeper_ask_store.rows_result ~base_path ~keeper_name with
    | Ok (Keeper_ask_store.Stored_rows rows) -> snd (List.assoc ask.ask_id rows)
    | Ok Missing_log -> fail "canonical answer disappeared"
    | Error error -> fail (Keeper_ask_store.read_error_to_string error) in
  let observe () = Wake.observe_followup ~base_path ~keeper_name ~ask ~resolution ()
      |> function Ok value -> value | Error detail -> fail detail in
  let before = observe () in
  check bool "no turn is invented from recording the answer" true
    (Yojson.Safe.Util.member "turn_started_at"
       (Yojson.Safe.Util.member "reaction_evidence" (Wake.followup_to_json before)) = `Null);
  let source = match pending_asks ~base_path ~keeper_name with
    | [source, _] -> source | _ -> fail "the answer's pointer did not persist exactly once" in
  check string "the followup source is the queued pointer"
    (Keeper_reaction_ledger.stimulus_id_of_event_queue source) before.stimulus_id;
  Keeper_reaction_ledger.record_event_queue_turn_started ~base_path ~keeper_name source;
  let entered = observe () |> Wake.followup_to_json in
  check bool "original source turn entry is observed" true
    (Yojson.Safe.Util.member "turn_started_at" (Yojson.Safe.Util.member "reaction_evidence" entered) <> `Null);
  let left, right = Eio.Fiber.pair observe observe in
  check string "concurrent native reader results retain the same exact source"
    left.stimulus_id right.stimulus_id;
  let other_payload = {Keeper_event_queue.ask_id="other-question"; channel=ask.continuation} in
  let other = {source with post_id=Keeper_event_queue.ask_answered_post_id other_payload;
      payload=Keeper_event_queue.Ask_answered other_payload} in
  Keeper_reaction_ledger.record_event_queue_turn_finished ~base_path ~keeper_name
    ~disposition:Keeper_reaction_ledger.Turn_disposition.Completed other;
  let unrelated = observe () |> Wake.followup_to_json in
  check bool "another question cannot supply a turn boundary" true
    (Yojson.Safe.Util.member "turn_finished_at" (Yojson.Safe.Util.member "reaction_evidence" unrelated) = `Null);
  Keeper_reaction_ledger.record_event_queue_turn_finished ~base_path ~keeper_name
    ~disposition:Keeper_reaction_ledger.Turn_disposition.Completed source;
  let finished = observe () |> Wake.followup_to_json in
  check bool "the original turn boundary is observed" true
    (Yojson.Safe.Util.member "turn_finished_at" (Yojson.Safe.Util.member "reaction_evidence" finished) <> `Null);
  check int "repeated observation never duplicates the pending source" 1
    (List.length (pending_asks ~base_path ~keeper_name));
  check bool "another Keeper cannot inherit this question's source" true
    (Result.is_error (Wake.observe_followup ~base_path ~keeper_name:"beta" ~ask ~resolution ()));
  List.iter (fun field -> check bool "followup metadata carries no human content or invented action" true
    (Yojson.Safe.Util.member field finished = `Null)) ["answers";"questions";"responder";"tool_action";"quarantine_reason"];
  Dated_jsonl.append (Dated_jsonl.open_store (Keeper_reaction_ledger.location ~base_path ~keeper_name))
    (`Assoc ["stimulus_id", `String left.stimulus_id; "record_kind", `String "reaction"]);
  let quarantined = observe () |> Wake.followup_to_json in
  check bool "quarantined matching row marks evidence incomplete" false
    (Yojson.Safe.Util.member "evidence_complete" (Yojson.Safe.Util.member "reaction_evidence" quarantined) |> Yojson.Safe.Util.to_bool);
  check bool "quarantined matching row exposes its quarantine reason code" true
    (match Yojson.Safe.Util.member "quarantine_reason" (Yojson.Safe.Util.member "reaction_evidence" quarantined) with
     | `String reason -> String.length reason > 0
     | _ -> false)
;;

let test_followup_keeps_original_task_through_archive_and_read_failure () =
  with_persistence @@ fun config ensure_keeper ->
  let base_path = config.Workspace.base_path and keeper_name = "alpha" in
  ensure_keeper keeper_name;
  let create title = match Workspace_task_create.add_task_with_result config
      ~title ~priority:3 ~description:"private Task description" with
    | Ok created -> created.task_id
    | Error error -> fail (Workspace_task_create.add_task_error_to_string error) in
  let original_id = create "original question Task" in
  let unrelated_id = create "a later unrelated Task" in
  let backlog () = Workspace_backlog.read_backlog_r config |> Result.get_ok in
  let original = List.find (fun (task : Masc_domain.task) -> task.id = original_id) (backlog ()).tasks in
  let unrelated = List.find (fun (task : Masc_domain.task) -> task.id = unrelated_id) (backlog ()).tasks in
  let replace tasks = Workspace_utils.with_file_lock config (Workspace_backlog.backlog_lock_path config)
      (fun () -> Workspace_backlog.write_backlog config {(backlog ()) with tasks}) in
  let at = "2026-10-17T00:00:00Z" in
  let done_status : Masc_domain.task_status = Done {assignee="other-worker";completed_at=at;notes=Some "private notes"} in
  let in_progress : Masc_domain.task_status = InProgress {assignee="replacement-worker";started_at=at} in
  replace [{original with task_status=in_progress};{unrelated with task_status=done_status}];
  let ask = persist_answer ~base_path ~keeper_name ~ask_id:"original-task" ~task_id:original_id () in
  let resolution ask = match Keeper_ask_store.rows_result ~base_path ~keeper_name with
    | Ok (Keeper_ask_store.Stored_rows rows) -> snd (List.assoc ask.Keeper_ask.ask_id rows)
    | Ok Missing_log -> fail "canonical answer disappeared"
    | Error error -> fail (Keeper_ask_store.read_error_to_string error) in
  let observe ask = match Wake.observe_followup ~base_path ~keeper_name ~ask ~resolution:(resolution ask) () with
    | Ok value -> value | Error detail -> fail detail in
  let check_status label location status = match (observe ask).linked_task with
    | Wake.Task_observed value ->
        check string (label ^ " original Task") original_id value.task_id;
        check bool (label ^ " phase and source") true
          (value.location=location && value.status=status && Float.is_finite value.observed_at)
    | Task_unlinked | Task_missing _ | Task_unavailable _ -> fail (label ^ ": Task not observed") in
  check_status "different worker and unrelated Done" Workspace_query.Task_backlog in_progress;
  let submitted : Masc_domain.task_status = AwaitingVerification
      {assignee="replacement-worker";started_at=at;submitted_at=at;verification_id="verification-original"} in
  replace [{original with task_status=submitted}];
  check_status "submission is awaiting verification" Workspace_query.Task_backlog submitted;
  let archived = {original with task_status=done_status} in
  Workspace_task_id.append_archive_tasks config [archived] |> Result.get_ok;
  replace [{unrelated with task_status=done_status}];
  let done_metadata : Masc_domain.task_status = Done {assignee="other-worker";completed_at=at;notes=None} in
  check_status "archived original" Workspace_query.Task_archive done_metadata;
  let wire = Wake.followup_to_json (observe ask) |> Yojson.Safe.to_string in
  List.iter (fun secret -> check bool "free text excluded" false (contains wire secret))
    ["private notes";"private Task description";"original question Task"];
  let cancelled : Masc_domain.task_status = Cancelled {cancelled_by="operator";cancelled_at=at;reason=None} in
  Workspace_task_id.append_archive_tasks config [{original with task_status=cancelled}] |> Result.get_ok;
  check_status "archive rewrite invalidates index" Workspace_query.Task_archive cancelled;
  Workspace_task_id.drop_archive_tasks config ~ids:[original_id] |> Result.get_ok;
  check bool "missing remains unobserved" true
    (match (observe ask).linked_task with Task_missing id -> id=original_id
     | Task_unlinked | Task_observed _ | Task_unavailable _ -> false);
  let write_archive rows = Workspace_utils.write_json config (Workspace_utils.archive_path config)
      (`Assoc ["tasks",`List rows;"last_updated",`String at]) in
  let original_json = Masc_domain.task_to_yojson archived in
  write_archive [original_json;`Assoc ["id",`String unrelated_id;"status",`String "corrupt"]];
  check_status "unrelated known-id corrupt row" Workspace_query.Task_archive done_metadata;
  write_archive [original_json;original_json];
  check bool "duplicate original identity is unavailable" true
    (match (observe ask).linked_task with Task_unavailable {task_id;_} -> task_id=original_id
     | Task_unlinked | Task_observed _ | Task_missing _ -> false);
  write_archive [`Assoc ["status",`String "done"]];
  check bool "unidentified row cannot prove absence" true
    (match (observe ask).linked_task with Task_unavailable _ -> true
     | Task_unlinked | Task_observed _ | Task_missing _ -> false);
  replace [{original with task_status=in_progress}];
  Workspace_task_id.drop_archive_tasks config ~ids:[original_id] |> Result.get_ok;
  check_status "restored primary" Workspace_query.Task_backlog in_progress;
  replace [{original with task_status=done_status}];
  write_archive [original_json];
  Workspace_utils.write_json config (Workspace_backlog.backlog_path config) (`String "broken primary");
  check bool "recovery and archive cannot replace unreadable primary" true
    (match (observe ask).linked_task with Task_unavailable _ -> true
     | Task_unlinked | Task_observed _ | Task_missing _ -> false);
  let unlinked = persist_answer ~base_path ~keeper_name ~ask_id:"no-task" () in
  check bool "unlinked question does not need Task storage" true
    (match (observe unlinked).linked_task with Task_unlinked -> true
     | Task_unavailable _ | Task_observed _ | Task_missing _ -> false);
  check int "observation never enqueued an answer" 0 (List.length (pending_asks ~base_path ~keeper_name))
;;

let test_followup_queue_settlement_does_not_invent_a_turn () =
  with_persistence @@ fun config ensure_keeper ->
  let base_path = config.Workspace.base_path and keeper_name = "alpha" in
  ensure_keeper keeper_name;
  let ask = record_open_ask ~base_path ~keeper_name ~ask_id:"queue-only" () in
  (match answer_as_the_route ~base_path ~keeper_name ~ask_id:ask.ask_id ~now:200. with
   | Ok _ -> () | Error failure -> fail (refusal_text failure));
  let resolution = match Keeper_ask_store.rows_result ~base_path ~keeper_name with
    | Ok (Keeper_ask_store.Stored_rows rows) -> snd (List.assoc ask.ask_id rows)
    | Ok Missing_log -> fail "answer disappeared"
    | Error error -> fail (Keeper_ask_store.read_error_to_string error) in
  let selection = match select_queue_entry ~base_path ~keeper_name ~now:300. ~ready:(fun _ -> true) with
    | Ok (Some selection) -> selection
    | Ok None -> fail "original wake not selected" | Error detail -> fail detail in
  (match Queue.terminalize_pending_turn_completed_result ~base_path keeper_name ~applied_at:301. ~selection with
   | Ok (Queue.Turn_source_acked _) -> ()
   | Ok Queue.Turn_selection_withdrawn -> fail "original selection withdrawn" | Error detail -> fail detail);
  let observed = match Wake.observe_followup ~base_path ~keeper_name ~ask ~resolution () with
    | Ok observed -> Wake.followup_to_json observed | Error detail -> fail detail in
  check bool "queue settlement is an independent positive fact" true
    (Yojson.Safe.Util.member "queue_settled_at" (Yojson.Safe.Util.member "reaction_evidence" observed) <> `Null);
  check bool "queue settlement supplies neither turn entry nor boundary" true
    (Yojson.Safe.Util.member "turn_started_at" (Yojson.Safe.Util.member "reaction_evidence" observed) = `Null
     && Yojson.Safe.Util.member "turn_finished_at" (Yojson.Safe.Util.member "reaction_evidence" observed) = `Null)
;;

let test_followup_matches_committed_answer_input_tool_rows () =
  with_persistence @@ fun config ensure_keeper ->
  Eio.Switch.run @@ fun sw ->
  Keeper_tool_call_log.reset_for_testing ();
  Eio.Switch.on_release sw (fun () ->
    Option.iter (fun store -> Keeper_tool_call_index.forget_for_ledger
        ~ledger_dir:(Dated_jsonl.base_dir store)) (Keeper_tool_call_log.store ());
    Keeper_tool_call_log.reset_for_testing ());
  let base_path = config.Workspace.base_path and keeper_name = "alpha" in
  ensure_keeper keeper_name;
  let task_id = match Workspace_task_create.add_task_with_result config ~created_by:keeper_name
      ~title:"original followup Task" ~priority:3 ~description:"independent observation fixture" with
    | Ok created -> created.task_id
    | Error error -> fail (Workspace_task_create.add_task_error_to_string error) in
  let ask = persist_answer ~base_path ~keeper_name ~ask_id:"tool-source" ~task_id () in
  let answers, answered_at, resolution = match Keeper_ask_store.rows_result ~base_path ~keeper_name with
    | Ok (Keeper_ask_store.Stored_rows rows) ->
        (match snd (List.assoc ask.ask_id rows) with
         | Keeper_ask.Answered_by ({answers;answered_at;_} as answer) ->
             answers, answered_at, Keeper_ask.Answered_by answer
         | Keeper_ask.Open | Keeper_ask.Withdrawn_because _ -> fail "answer was not canonical")
    | Ok Missing_log -> fail "canonical answer disappeared"
    | Error error -> fail (Keeper_ask_store.read_error_to_string error) in
  let row = Keeper_world_observation.pending_board_event_of_ask_answer
      ~meta ~ask ~answers ~responder ~answered_at in
  let source = match row.event_kind with
    | Keeper_world_observation.Ask_answered_row {answer_source_id=Some source;_} -> source
    | Ask_answered_row {answer_source_id=None;_}
    | Board_post_created _ | Board_post_updated _ | Board_comment_added _
    | Board_reaction_changed _ | Board_vote_cast _
    | Delegate_completed _ | Composition_completed | Fork_completed _
    | Schedule_due _ | External_attention _ | Completion_authority_rejected _
    | Task_outcome _ | Task_cancelled _ | Work_event _ ->
      fail "canonical answer input did not retain its exact source" in
  let other_source = Keeper_ask.answer_source_id ~ask_id:ask.ask_id ~answered_at:(answered_at+.1.)
      |> Option.get in
  Keeper_tool_call_log.init ~base_path ();
  let observe () = match Wake.observe_followup ~base_path ~keeper_name ~ask ~resolution () with
    | Ok value -> value | Error detail -> fail detail in
  let actions () = match (observe ()).tool_actions with
    | Ok actions -> actions | Error detail -> fail detail in
  check int "an initialized ledger does not invent a Tool result" 0 (actions ()).observed_count;
  let original = Keeper_tool_call_log.create_turn_ctx_cell ()
  and interleaved = Keeper_tool_call_log.create_turn_ctx_cell () in
  Keeper_tool_call_log.set_turn_context ~cell:original ~trace_id:"original-trace"
    ~keeper_turn_id:17 ~answer_source_ids:[source] ();
  Keeper_tool_call_log.set_turn_context ~cell:interleaved ~trace_id:"other-trace"
    ~keeper_turn_id:18 ~answer_source_ids:[other_source] ();
  (* [Sys.opaque_identity] makes each call build its own record. With
     [create] inlined and every field constant, the compiler may build the
     record once and hand that one block to every call; the log tells
     invocations apart by [==], so two calls would be one invocation. *)
  let invocation () = Agent_core.Tool_contract.Invocation.create
      ~tool_use_id:"repeated-provider-id" ~turn:(Sys.opaque_identity 1)
      ~schedule:{planned_index=0;batch_index=0;batch_size=1;execution_mode=Serial}
      ~completion:Agent_core.Tool_contract.Continue_after_success in
  let emit ?disposition ~invocation ~cell ~keeper_name ~execution_id ~wire_outcome () =
    let context = Keeper_tool_call_log_context.get_turn_context_record ~cell () in
    Keeper_tool_call_log.log_call ~keeper_name ~tool_name:"Read"
      ~input:(`Assoc []) ~output_text:"private result" ~duration_ms:1. ~wire_outcome ?disposition
      ~execution_id:(Ids.Execution_id.of_string execution_id)
      ~physical_execution_id:(Keeper_tool_call_log.invocation_execution_id ~invocation)
      ?trace_id:context.trace_id ?keeper_turn_id:context.keeper_turn_id
      ~answer_source_ids:context.answer_source_ids ~on_committed:(fun () -> ()) () in
  let original_invocation = invocation () in
  emit ~invocation:original_invocation ~cell:original ~keeper_name ~execution_id:"original-tool" ~wire_outcome:Tool_result.Ok ();
  emit ~invocation:(invocation ()) ~cell:interleaved ~keeper_name ~execution_id:"other-answer-time" ~wire_outcome:Tool_result.Ok ();
  emit ~invocation:(invocation ()) ~cell:original ~keeper_name:"beta" ~execution_id:"other-keeper" ~wire_outcome:Tool_result.Ok ();
  let observed = actions () in
  check int "only the original canonical answer input supplies a Tool result" 1 observed.observed_count;
  (match observed.latest with
   | Some action ->
       check string "the original logical identity survives interleaved context" "original-tool" action.execution_id;
       check string "the physical invocation survives repeated access"
         (Ids.Execution_id.to_string (Keeper_tool_call_log.invocation_execution_id ~invocation:original_invocation))
         action.physical_execution_id;
       check string "the original input turn remains exact" "original-trace" action.trace_id;
       check int "the original Keeper turn remains exact" 17 action.keeper_turn_id
   | None -> fail "physical Tool identity was lost");
  let reaction_path = Keeper_reaction_ledger.store_dir ~base_path ~keeper_name in
  let detached = reaction_path ^ ".fixture-detached" in
  let had_reactions = Sys.file_exists reaction_path in
  if had_reactions then Unix.rename reaction_path detached;
  Fs_compat.mkdir_p (Filename.dirname reaction_path);
  Fun.protect ~finally:(fun () ->
      Unix.unlink reaction_path;
      if had_reactions then Unix.rename detached reaction_path) (fun () ->
    Out_channel.with_open_bin reaction_path (fun channel -> output_string channel "unreadable reaction directory\n");
    let partial = observe () in
    check bool "reaction storage failure stays explicit" true (Result.is_error partial.reactions);
    check int "reaction storage failure cannot hide a committed Tool result" 1
      (match partial.tool_actions with Ok actions -> actions.observed_count | Error detail -> fail detail);
    check bool "reaction storage failure cannot hide the original Task" true
      (match partial.linked_task with
       | Wake.Task_observed value -> value.task_id=task_id && value.status=Masc_domain.Todo
       | Task_unlinked | Task_missing _ | Task_unavailable _ -> false);
    let wire = Wake.followup_to_json partial in
    check bool "reaction failure is an unavailable branch, not empty turn evidence" true
      (Yojson.Safe.Util.member "reaction_evidence" wire = `Assoc ["state", `String "unavailable"]);
    check int "partial evidence observation does not enqueue a wake" 0
      (List.length (pending_asks ~base_path ~keeper_name)));
  let failed_invocation = invocation () in
  emit ~invocation:failed_invocation ~cell:original ~keeper_name ~execution_id:"failed-tool" ~wire_outcome:Tool_result.Error ();
  check int "observed errors are results, not proof of successful effects" 2 (actions ()).observed_count;
  emit ~invocation:(invocation ()) ~cell:original ~keeper_name ~execution_id:"failed-tool" ~wire_outcome:Tool_result.Ok ();
  check int "a fresh recheck of one logical node is a distinct physical result" 3 (actions ()).observed_count;
  emit ~disposition:(Tool_result.Completed ()) ~invocation:(invocation ()) ~cell:original
    ~keeper_name ~execution_id:"typed-completed" ~wire_outcome:Tool_result.Error ();
  emit ~disposition:(Tool_result.Deferred ()) ~invocation:(invocation ()) ~cell:original
    ~keeper_name ~execution_id:"typed-deferred" ~wire_outcome:Tool_result.Error ();
  emit ~disposition:(Tool_result.Failed Tool_result.Runtime_failure) ~invocation:(invocation ()) ~cell:original
    ~keeper_name ~execution_id:"typed-failed" ~wire_outcome:Tool_result.Ok ();
  emit ~invocation:(invocation ()) ~cell:original ~keeper_name ~execution_id:"unknown-result"
    ~wire_outcome:Tool_result.Unknown ();
  (* Append a structurally valid physical observation whose outcome field is
     damaged. Its original answer/turn identity stays in the cohort. *)
  let path = Keeper_tool_call_log.current_log_path () |> Option.get in
  let template = Fs_compat.load_file path |> String.split_on_char '\n'
    |> List.filter_map (fun line -> if String.trim line="" then None else Some (Yojson.Safe.from_string line))
    |> List.find (fun row -> Yojson.Safe.Util.member "execution_id" row = `String "original-tool") in
  let malformed_id = Keeper_tool_call_log.invocation_execution_id ~invocation:(invocation ()) |> Ids.Execution_id.to_string in
  let malformed = match template with
    | `Assoc fields -> `Assoc (("physical_execution_id",`String malformed_id)
        :: ("execution_id",`String "malformed-result") :: ("disposition",`Bool true)
        :: List.filter (fun (key,_) -> not (List.mem key ["physical_execution_id";"execution_id";"disposition"])) fields)
    | _ -> fail "committed fixture result was not an object" in
  let channel = open_out_gen [Open_wronly;Open_append;Open_binary] 0o600 path in
  Fun.protect ~finally:(fun () -> close_out channel) (fun () ->
    output_string channel (Yojson.Safe.to_string malformed ^ "\n"));
  let classified = actions () in
  check int "every original physical result remains observed" 8 classified.observed_count;
  check int "typed completion wins over a failed wire delivery" 3 classified.outcomes.succeeded;
  check int "typed and wire failures remain failures" 2 classified.outcomes.failed;
  check int "typed deferral is not flattened into wire failure" 1 classified.outcomes.deferred;
  check int "unknown outcome remains separate" 1 classified.outcomes.unsettled;
  check int "malformed outcome retains its physical observation" 1 classified.outcomes.malformed;
  check bool "Tool outcomes cannot advance the original Task" true
    (match (observe ()).linked_task with
     | Wake.Task_observed value -> value.task_id=task_id && value.status=Masc_domain.Todo
     | Task_unlinked | Task_missing _ | Task_unavailable _ -> false);
  Keeper_tool_call_log.log_call ~keeper_name ~tool_name:"native-operand"
    ~input:(`Assoc []) ~output_text:"logical value" ~duration_ms:0. ~wire_outcome:Tool_result.Ok
    ~execution_id:(Ids.Execution_id.of_string "logical-only")
    ~answer_source_ids:[source] ~on_committed:(fun () -> ()) ();
  check int "a logical-only row neither invents a call nor hides known physical results" 8 (actions ()).observed_count;
  check int "observing Tool rows does not enqueue an answer again" 0
    (List.length (pending_asks ~base_path ~keeper_name));
  emit ~invocation:failed_invocation ~cell:original ~keeper_name ~execution_id:"failed-tool" ~wire_outcome:Tool_result.Error ();
  check bool "duplicate execution evidence cannot become a confident count" true
    (Result.is_error (observe ()).tool_actions);
  let path = Keeper_tool_call_log.current_log_path () |> Option.get in
  Fs_compat.save_file path "";
  emit ~invocation:(invocation ()) ~cell:interleaved ~keeper_name ~execution_id:"replacement-unrelated" ~wire_outcome:Tool_result.Ok ();
  check int "ledger shrink rebuilds source membership instead of inheriting stale offsets" 0
    (actions ()).observed_count;
  Keeper_tool_call_log.init ~base_path:(Filename.concat base_path "other-workspace") ();
  check bool "another workspace cannot supply a Tool observation" true
    (Result.is_error (observe ()).tool_actions)
;;

let () =
  run "keeper_ask_answer_wake"
    [ ( "wake"
      , [ test_case "real Ask producer preserves frozen source through storage and answer" `Quick
            test_ask_producer_keeps_frozen_source_through_answer
        ; test_case "original question input uses canonical store and preserves absent bindings" `Quick
            test_original_question_input_uses_canonical_store_and_keeps_unlinked_state
        ; test_case "original linked Task survives archive and read failure" `Quick
            test_followup_keeps_original_task_through_archive_and_read_failure
        ; test_case "Tool followup binds exact canonical answer inputs and committed rows" `Quick
            test_followup_matches_committed_answer_input_tool_rows
        ; test_case "queue settlement does not invent a turn" `Quick
            test_followup_queue_settlement_does_not_invent_a_turn
        ; test_case "followup reads exact source without waking" `Quick
            test_followup_reads_exact_source_without_waking
        ; test_case "followup publishes original Task source before aggregate join" `Quick
            test_followup_publishes_sources_before_join
        ; test_case "the wake survives the queue" `Quick test_the_wake_survives_the_queue
        ; test_case "the wake is keyed by the question" `Quick
            test_the_wake_is_keyed_by_the_question
        ; test_case "a recorded answer is a success" `Quick
            test_a_recorded_answer_is_a_success
        ; test_case "an answer commits its pointer with it" `Quick
            test_an_answer_commits_its_pointer_with_it
        ; test_case "Slack answer is bound to the actor and posted message" `Quick
            test_slack_answer_requires_the_original_post
        ; test_case "an answer returns to the Slack conversation that asked" `Quick
            test_an_answer_returns_to_the_slack_conversation_that_asked
        ; test_case "a Slack answer waits for its app to reopen" `Quick
            test_slack_answer_waits_for_the_verified_app
        ; test_case "an answer from elsewhere returns to the Keeper" `Quick
            test_an_answer_from_elsewhere_returns_to_the_keeper
        ; test_case "a question asked in Slack goes to that thread through the Gate" `Quick
            test_a_question_asked_in_slack_goes_to_that_thread_through_the_gate
        ; test_case "dashboard fallback verifies the owner and workspace after approval" `Quick
            test_slack_fallback_needs_the_current_owner_and_workspace
        ; test_case "Slack owner receives private refusals and answers the original post" `Quick
            test_slack_owner_submission_uses_the_posted_message
        ; test_case "post history survives a receipt failure" `Quick
            (test_post_history_survives_a_missing_receipt ~replace:false)
        ; test_case "receipt recovery cannot edit a prior registration's post" `Quick
            (test_post_history_survives_a_missing_receipt ~replace:true)
        ; test_case "Slack controls respect revocation and rate limits on recovery" `Quick
            test_slack_control_recovery_respects_authority_and_rate_limits
        ; test_case "a question Slack cannot show is still recorded" `Quick
            test_a_question_slack_cannot_show_is_still_recorded
        ; test_case "a question asked elsewhere is not posted" `Quick
            test_a_question_asked_elsewhere_is_not_posted
        ; test_case "an answer returns to the Discord conversation that asked" `Quick
            test_an_answer_returns_to_the_discord_conversation_that_asked
        ; test_case "a woken turn asks in Discord for no one" `Quick
            test_a_woken_turn_asks_in_discord_for_no_one
        ; test_case "a question asked in Discord goes to that channel through the Gate" `Quick
            test_a_question_asked_in_discord_goes_to_that_channel_through_the_gate
        ; test_case "Discord binds a click to a post and its opening user" `Quick
            test_discord_click_has_one_author_and_one_answer
        ; test_case "Discord loses an ACK and two fresh clicks overlap" `Quick
            test_discord_ack_loss_and_overlapping_answers
        ; test_case "a question Discord cannot show is still recorded" `Quick
            test_a_question_discord_cannot_show_is_still_recorded
        ; test_case "the message shows the whole question" `Quick
            test_the_message_shows_the_whole_question
        ; test_case "the Keeper hears what became of the post" `Quick
            test_the_keeper_hears_what_became_of_the_post
        ; test_case "a shutdown hold records no answer" `Quick
            test_a_shutdown_hold_records_no_answer
        ; test_case "a queue failure records no answer" `Quick
            test_a_queue_failure_records_no_answer
        ; test_case "a consumed answer admits no second pointer" `Quick
            test_a_consumed_answer_admits_no_second_pointer
        ; test_case "already answered receipt keeps the conflict" `Quick
            test_already_answered_receipt_keeps_the_conflict
        ; test_case "withdrawal has its own conflict receipt" `Quick
            test_withdrawn_question_has_a_distinct_conflict_receipt
        ] )
    ; ( "row"
      , [ test_case "the row says what the human picked" `Quick
            test_the_row_says_what_the_human_picked
        ; test_case "written and skipped answers are readable" `Quick
            test_written_and_skipped_answers_are_readable
        ; test_case "complete multi-question answers reach the prompt" `Quick
            test_complete_multi_question_answers_reach_the_prompt
        ; test_case "the row is one the turn renders" `Quick
            test_the_row_is_one_the_turn_renders
        ; test_case "the row is not a Board post" `Quick
            test_the_row_is_not_a_board_post
        ] )
    ]
;;
