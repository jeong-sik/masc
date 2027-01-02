(* A Keeper turn in its turn log (RFC librarian-call-only-proposes §5.2):
   [Keeper_turn_log_turn.around] writes the turn's [Opened] and, on every way
   out, its [Closed]. Histories are written by the checkpoint store's own
   save and the log is read back from its file. *)

open Alcotest
module App_log = Log
module Log = Masc.Keeper_turn_log
module Codec = Masc.Keeper_turn_log_codec
module Recorder = Masc.Keeper_turn_log_recorder
module Writer = Masc.Keeper_turn_log_writer
module Turn = Masc.Keeper_turn_log_turn
module Store = Masc.Keeper_checkpoint_store
module Keeper_turn_continuity = Masc.Keeper_turn_continuity
module Keeper_turn_driver_try_provider = Masc.Keeper_turn_driver_try_provider
module Objects = Agent_core.Checkpoint_objects

let session_id = "trace-1"
let keeper_name = "turn-keeper"

let in_workspace test () =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let base_path = Filename.temp_file "test_turn_log_turn_" "" in
  Unix.unlink base_path;
  Unix.mkdir base_path 0o755;
  let place : Recorder.place =
    { keepers_dir = Filename.concat base_path "keepers"
    ; base_path
    ; keeper_name
    ; session_dir = Filename.concat base_path "session"
    ; session_id
    }
  in
  Unix.mkdir place.session_dir 0o755;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () -> test place)
;;

let message role text : Agent_core.Types.message =
  { origin = Llm_provider.Types.Conversation
  ; role
  ; content = [ Text text ]
  ; name = None
  ; tool_call_id = None
  ; metadata = []
  }
;;

(* Turn [n] of the history written by [who]: a question and its answer. *)
let turn_messages ?(who = "a") n =
  [ message User (Printf.sprintf "%s asks %d" who n)
  ; message Assistant (Printf.sprintf "%s answers %d" who n)
  ]
;;

let checkpoint ~turn_count messages : Agent_core.Checkpoint.t =
  { provider_binding = None
  ; version = Agent_core.Checkpoint.checkpoint_version
  ; session_id
  ; agent_name = "turn-log-turn"
  ; model = "test-model"
  ; system_prompt = None
  ; messages
  ; usage = Agent_core.Types.empty_usage
  ; turn_count
  ; created_at = 1000.0
  ; tools = []
  ; tool_choice = None
  ; disable_parallel_tool_use = false
  ; temperature = None
  ; top_p = None
  ; top_k = None
  ; min_p = None
  ; reasoning_effort = None
  ; enable_thinking = None
  ; preserve_thinking = None
  ; response_format = Agent_core.Types.Off
  ; cache_system_prompt = false
  ; context = Agent_core.Context.create_sync ()
  ; pending_input = None
  ; working_context = None
  }
;;

let save (place : Recorder.place) ~boundary ~turn_count messages =
  match
    Store.save_agent_core_classified ~session_dir:place.session_dir ~history_retained:0 ~boundary
      (checkpoint ~turn_count messages)
  with
  | Ok (Store.Saved _) -> ()
  | Ok (Store.Stale_noop _) -> failf "save %d was read as stale" turn_count
  | Error detail -> failf "save %d: %s" turn_count detail
;;

(* Turns [first .. last] saved one by one, each closing. *)
let save_turns ?who place ~first ~last messages =
  let rec go n messages =
    if n <= last
    then (
      let messages = messages @ turn_messages ?who n in
      save place ~boundary:Objects.Turn_closes ~turn_count:n messages;
      go (n + 1) messages)
    else messages
  in
  go first messages
;;

let log_path (place : Recorder.place) =
  Masc.Keeper_turn_log_store.path_for_keepers_dir ~keepers_dir:place.keepers_dir
    ~keeper_id:place.keeper_name
;;

let log_lines place =
  let path = log_path place in
  if Sys.file_exists path
  then
    List.filter_map
      (fun row ->
         if String.equal row ""
         then None
         else (
           match Codec.of_json (Yojson.Safe.from_string row) with
           | Ok line -> Some line
           | Error error -> fail (Masc.Keeper_memory_os_types.wire_error_to_string error)))
      (String.split_on_char '\n' (Fs_compat.load_file path))
  else []
;;

let slices_text slices =
  String.concat ","
    (List.map (fun (slice : Log.slice) -> Printf.sprintf "%d+%d" slice.skip slice.take) slices)
;;

let outcome_text : Log.outcome -> string = function
  | Completed -> "completed"
  | Errored -> "errored"
  | Cancelled -> "cancelled"
  | Save_failed -> "save failed"
  | Stale_save -> "stale save"
  | Close_missing -> "close missing"
  | Process_exited -> "process exited"
  | Rolled_over -> "rolled over"
;;

let cause_text : Log.reset_cause -> string = function
  | Announced Cleared -> "cleared"
  | Announced Recovered -> "recovered"
  | Unannounced -> "unannounced"
;;

(* Messages are written as counts, and a run as skip+take of each bundle. *)
let line_text : Log.line -> string = function
  | Log_started { mark; _ } -> Printf.sprintf "started at %d" mark.closed_messages
  | Opened { turn_ref; baseline; _ } ->
    Printf.sprintf "opened %d at %d" (Ids.Turn_ref.absolute_turn turn_ref) baseline.closed_messages
  | Closed { outcome; after; unattributed; own; _ } ->
    Printf.sprintf "closed %s at %d, before [%s], own [%s]" (outcome_text outcome)
      after.closed_messages (slices_text unattributed) (slices_text own)
  | Reset { cause; before; after; closed_before; _ } ->
    Printf.sprintf "reset %s %d to %d [%s]" (cause_text cause) before.closed_messages
      after.closed_messages (slices_text closed_before)
;;

let log_text place = String.concat "\n" (List.map line_text (log_lines place))


let turn_ref n = Ids.Turn_ref.make ~trace_id:session_id ~absolute_turn:n

(* One turn around [body]. The answer says whether the turn completed. *)
let turn ?(task = Log.No_task) ?(stimuli = []) place n body =
  Turn.around ~place ~turn_ref:(turn_ref n) ~runtime:"test-runtime" ~task ~stimuli
    ~succeeded:Result.is_ok body
;;

let failures site =
  Masc.Otel_metric_store.metric_value_or_zero
    Keeper_metrics.(to_string TurnLogAppendFailures)
    ~labels:[ "keeper", keeper_name; "site", site ]
    ()
;;

let open_close_failures () =
  Masc.Otel_metric_store.metric_value_or_zero
    Keeper_metrics.(to_string TurnLogOpenCloseFailures)
    ~labels:[ "keeper", keeper_name ]
    ()
;;

let open_messages (place : Recorder.place) =
  match Masc.Keeper_turn_log_head.read ~session_dir:place.session_dir ~session_id:place.session_id with
  | Ok head -> head.open_messages
  | Error error -> fail (Masc.Keeper_checkpoint_store_session.checkpoint_load_error_to_string error)
;;

(* A save in the middle of turn [n], as the turn path makes it: the history
   so far and the turn's two messages, left open, and the turn told of it. *)
let open_save place turn n history =
  let history = history @ turn_messages n in
  save place ~boundary:Objects.Turn_continues ~turn_count:n history;
  Turn.note_open_save turn;
  history
;;

let every_exit = [ Turn.Returned_ok; Returned_error; Raised; Cancelled ]
let every_save =
  [ None; Some Turn.Saved; Some Saved_leaving_last_round_open; Some Stale; Some Failed ]

let ending_text : Writer.ending -> string = function
  | Completed -> "completed"
  | Errored -> "errored"
  | Cancelled -> "cancelled"
  | Save_failed -> "save failed"
  | Stale_save -> "stale save"
  | Rolled_over -> "rolled over"
;;

let test_the_label_of_an_end () =
  let row exit = String.concat ", " (List.map (fun save -> ending_text (Turn.ending exit save)) every_save) in
  check (list string) "by exit, for no closing save, saved, saved leaving the last round open, stale, failed"
    [ "completed, completed, rolled over, stale save, save failed"
    ; "errored, errored, errored, stale save, save failed"
    ; "errored, errored, errored, stale save, save failed"
    ; "cancelled, cancelled, cancelled, cancelled, cancelled"
    ]
    (List.map row every_exit)
;;

let ok_or_fail label = function
  | Ok value -> value
  | Error detail -> failf "%s: %s" label detail
;;

let stimulus_text stimulus =
  Yojson.Safe.to_string (Masc.Keeper_turn_log_stimulus_codec.to_json stimulus)
;;

(* One entry of each kind the event queue holds, and the line type it
   becomes. The conversion is a total match, so a new kind of entry does not
   compile until it has a line type. This pins which ids and names each one
   keeps and that no two kinds share a line type. *)
let test_every_kind_of_queue_entry () =
  let module Q = Keeper_event_queue in
  let module Stimulus = Masc.Keeper_turn_log_stimulus_codec in
  let channel =
    ok_or_fail "channel" (Keeper_continuation_channel.dashboard ~thread_id:"thread-1")
  in
  let signal kind : Q.board_stimulus =
    { kind
    ; author = "alice"
    ; title = "a title"
    ; content = "a body"
    ; hearth = None
    ; updated_at = None
    ; audience = Audience_discoverable
    }
  in
  let queued ?(post_id = "queue-id") payload : Q.stimulus =
    { post_id; urgency = Normal; arrived_at = 10.0; payload }
  in
  let judge : Masc_domain.completion_authority = Human_operator { operator_id = "owner" } in
  let entries =
    [ ( queued ~post_id:"post-9" (Board_signal (signal Post_created))
      , {|{"kind":"board","post":"post-9","author":"alice","event":"post_created"}|} )
    ; ( queued ~post_id:"post-9"
          (Board_signal (signal (Post_updated { content_updated_at = 5.0 })))
      , {|{"kind":"board","post":"post-9","author":"alice","event":"post_updated"}|} )
    ; ( queued ~post_id:"post-9"
          (Board_signal (signal (Comment_added { comment_id = "comment-3"; parent_id = None })))
      , {|{"kind":"board","post":"post-9","author":"alice","event":"comment_added","comment":"comment-3"}|}
      )
    ; ( queued ~post_id:"post-9"
          (Board_signal
             (signal
                (Reaction_changed
                   { target_type = Reaction_post
                   ; target_id = "post-9"
                   ; user_id = "bob"
                   ; emoji = "+1"
                   ; reacted = true
                   })))
      , {|{"kind":"board","post":"post-9","author":"alice","event":"reaction_changed","by":"bob"}|}
      )
    ; ( queued ~post_id:"post-9"
          (Board_signal
             (signal
                (Vote_cast
                   { target = Vote_on_post "post-9"
                   ; target_author = "alice"
                   ; voter = "carol"
                   ; direction = Vote_up
                   })))
      , {|{"kind":"board","post":"post-9","author":"alice","event":"vote_cast","by":"carol"}|} )
    ; ( queued ~post_id:"post-9" (Board_routing_pending (signal Post_created))
      , {|{"kind":"board_routing_pending","post":"post-9","author":"alice","event":"post_created"}|}
      )
    ; ( queued ~post_id:"post-9"
          (Board_attention
             { candidate_id = "candidate-1"
             ; signal = signal Post_created
             ; admission = Keeper_event_queue.Judged_relevant
             })
      , {|{"kind":"board_attention","candidate":"candidate-1","post":"post-9","author":"alice","event":"post_created"}|}
      )
    ; queued Bootstrap, {|{"kind":"bootstrap"}|}
    ; queued (Tool_result_ready { tr_receipt_id = "receipt-1"; tr_channel = (Keeper_continuation_channel.unrouted "test receipt") }), {|{"kind":"tool_result","receipt":"receipt-1"}|}
    ; ( queued
          (Schedule_due
             { occurrence_id = "occurrence-1"
             ; schedule_instance_id = "instance-1"
             ; schedule_id = "schedule-1"
             ; due_at = 9.0
             ; payload_digest = "digest"
             ; title = None
             ; message = "a message"
             ; result_delivery = None
             })
      , {|{"kind":"schedule","schedule":"schedule-1","occurrence":"occurrence-1"}|} )
    ; ( queued (Connector_attention { event_id = "attention-1"; channel })
      , {|{"kind":"connector","attention":"attention-1"}|} )
    ; ( queued (Hitl_resolved { approval_id = "approval-1"; decision = Hitl_approved; channel })
      , {|{"kind":"hitl","approval":"approval-1"}|} )
    ; queued (Ask_answered { ask_id = "ask-1"; channel }), {|{"kind":"ask","ask":"ask-1"}|}
    ; ( queued
          (Completion_authority_rejected
             { car_task_id = "task-1"
             ; car_verification_id = "verification-1"
             ; car_reason = "a reason"
             ; car_authority = judge
             })
      , {|{"kind":"completion_rejected","task":"task-1","verification":"verification-1","judge":"human_operator","operator":"owner"}|}
      )
    ; ( queued
          (Task_outcome
             { to_task_id = "task-1"
             ; to_verification_id = "verification-1"
             ; to_producer = "producer"
             ; to_authority = System_llm_agent { agent_run_id = "judge-run-1" }
             })
      , {|{"kind":"completion_approved","task":"task-1","verification":"verification-1","judge":"system_agent","run":"judge-run-1"}|}
      )
    ; ( queued
          (Task_cancelled { tc_task_id = "task-2"; tc_cancelled_by = "dave"; tc_reason = None })
      , {|{"kind":"task_cancelled","task":"task-2","by":"dave"}|} )
    ; ( queued (Workspace_message { wmsg_request_id = "request-1"; wmsg_from = "erin" })
      , {|{"kind":"workspace_message","request":"request-1","from":"erin"}|} )
    ; ( queued
          (Delegate_completed
             { dc_operation_id = "operation-1"
             ; dc_keeper = "frank"
             ; dc_terminal = Delegate_no_reply
             ; dc_writers = None
             })
      , {|{"kind":"delegate","operation":"operation-1","keeper":"frank"}|} )
    ; ( queued
          (Fork_completed { fk_id = "fork-1"; fk_receipt = "result"; fk_channel = channel })
      , {|{"kind":"fork","fork":"fork-1","receipt":"result"}|} )
    ; ( queued
          (Check_run_finished
             { cr_run_id = "run-1"; cr_sentence = "a sentence"; cr_channel = channel })
      , {|{"kind":"check_run","run":"run-1"}|} )
    ; ( queued (Patchbay_event
           { pe_event_id = "event-1"
           ; pe_sentence = "a sentence"
           ; pe_operator_summary = None
           ; pe_outcome = None
           ; pe_receiver_admitted = false
           ; pe_cue = None
           })
      , {|{"kind":"patchbay_event","event":"event-1"}|} )
    ]
  in
  let converted ((entry : Q.stimulus), expected) =
    let value = Turn.stimulus entry in
    let encoded = Stimulus.to_json value in
    check string "queue entry on the wire" expected (Yojson.Safe.to_string encoded);
    (match Stimulus.of_json encoded with
     | Ok decoded -> check bool "reading the line retains the queue data" true (decoded = value)
     | Error error -> fail (Masc.Keeper_memory_os_types.wire_error_to_string error));
    Q.payload_kind_label entry.payload, Yojson.Safe.Util.(encoded |> member "kind" |> to_string)
  in
  (* Several Board events share a queue kind. Count that mapping once. *)
  let pairs =
    List.sort_uniq
      (fun (queue_kind, line_kind) (other_queue_kind, other_line_kind) ->
         match String.compare queue_kind other_queue_kind with
         | 0 -> String.compare line_kind other_line_kind
         | order -> order)
      (List.map converted entries)
  in
  let labels = List.map fst pairs in
  check (list string) "each queue kind maps to one line type"
    (List.sort_uniq String.compare labels) labels;
  check (list string) "each accepted line type comes from one queue kind"
    (List.sort String.compare Stimulus.kind_tokens)
    (List.sort String.compare (List.map snd pairs))
;;

let test_a_turn_names_what_woke_it =
  in_workspace
  @@ fun place ->
  let stimuli : Log.stimulus list =
    [ Workspace_message { request = "request-1"; from = "erin" }
    ; Board { post = "post-9"; author = "alice"; event = Comment_added { comment = "comment-3" } }
    ]
  in
  let (_ : (unit, string) result) = turn ~stimuli place 1 (fun (_ : Turn.t) -> Ok ()) in
  let (_ : (unit, string) result) = turn place 2 (fun (_ : Turn.t) -> Ok ()) in
  let woken =
    List.filter_map
      (function
        | Log.Opened { stimuli; _ } -> Some (String.concat " " (List.map stimulus_text stimuli))
        | Log_started _ | Closed _ | Reset _ -> None)
      (log_lines place)
  in
  check (list string) "each Opened carries its own, in order"
    [ {|{"kind":"workspace_message","request":"request-1","from":"erin"} {"kind":"board","post":"post-9","author":"alice","event":"comment_added","comment":"comment-3"}|}
    ; ""
    ]
    woken
;;

let test_a_turn_that_completes =
  in_workspace
  @@ fun place ->
  let answer =
    turn place 1 (fun turn ->
      let (_ : Agent_core.Types.message list) = save_turns place ~first:1 ~last:1 [] in
      Turn.note_closing_save turn Saved;
      Ok "done")
  in
  check (result string string) "the body's answer is the turn's" (Ok "done") answer;
  check string "its two lines" "started at 0\nopened 1 at 0\nclosed completed at 2, before [], own [0+2]"
    (log_text place)
;;

exception Turn_broke

(* Use the actual receipt finalizer between the two history writers.
   A rejected append affects a successful turn, never the original error.
   The store supplies the real closing result, including stale saves
   and checkpoint errors that fail the turn before the receipt. *)
let test_returned_histories mode ~append () =
  in_workspace (fun place ->
    let open Masc in
    let module M = Keeper_runtime_manifest in
    let module Finish = Keeper_turn_finish in
    let config = Workspace.default_config place.base_path in
    let meta = match Masc_test_deps.meta_of_json_fixture
        (`Assoc ["name", `String keeper_name; "trace_id", `String session_id]) with
      | Ok value -> value
      | Error error -> fail error in
    let tool_surface : Keeper_agent_tool_surface.tool_surface_metrics =
      { turn_lane = Lane_tool_optional; config_root = ""; runtime_config_path = None } in
    let acc = Keeper_run_tools_hook_accumulator.create ~meta ~tool_surface
        ~turn_started:(Mtime_clock.now ()) in
    let n = 11 and runtime_id = "test-runtime" in
    let saved log =
      let messages = match mode with
        | `Save_error ->
          let orphan = { (message Tool "unmatched") with
            content = [ ToolResult { tool_use_id = "missing"; content = "failed"
              ; outcome = Tool_succeeded; json = None; content_blocks = None } ]
            ; tool_call_id = Some "missing" } in
          [message User "start"; orphan]
        | `Stale ->
          save place ~boundary:Objects.Turn_closes ~turn_count:2 (turn_messages 2);
          turn_messages 1
        | `Saved -> turn_messages 1
        | `Provider_error -> fail "provider failure reached the save" in
      let written = checkpoint ~turn_count:1 messages in
      let observed = Store.save_agent_core_classified ~session_dir:place.session_dir
          ~history_retained:0 ~boundary:Objects.Turn_closes written in
      let recorded = match mode, observed with
        | `Save_error, Error reason ->
          Error (Keeper_agent_error.checkpoint_persistence_error ~keeper_name ~detail:reason)
        | `Saved, Ok (Store.Saved { checkpoint = stored; _ }) -> Ok (Some (Keeper_turn_history.Full stored))
        | `Stale, Ok (Store.Stale_noop _) -> Ok None
        | _, Error reason -> fail reason
        | _, Ok _ -> fail "unexpected checkpoint classification" in
      Turn.checkpoint_result log ~rollover:false recorded in
    let run log : (Keeper_agent_result.run_result, _) result =
      let observed = match mode with
        | `Provider_error -> Error (Agent_core.Error.Internal "provider error")
        | `Save_error | `Stale | `Saved -> saved log in
      match observed with
      | Error error -> Error error
      | Ok history -> Ok
        { response_text = "done"; turn_outcome = Visible_reply; terminal_effect_receipt = None
        ; model_used = "model"; runtime_id; max_context = 1000
        ; prompt_metrics = Keeper_agent_prompt_metrics.build_prompt_metrics
            ~system_prompt:"" ~dynamic_context:"" ~user_message:""
        ; ctx_composition =
            { input_tokens = None; input_provenance = None
            ; attribution = Not_measured Dispatch_not_reached }
        ; runtime_observation = None; turn_count = 1; final_agent_core_turn_ordinal = Some 0
        ; usage = Inference_utils.zero_usage; usage_reported = false; usage_scope = Per_request
        ; tool_calls = []; completion_contract_result = Completion_observation_unknown
        ; operator_disposition = None; official_client_settlement = None; history
        ; cooperative_boundary = None; trace_ref = None; run_validation = None
        ; stop_reason = Completed { provider_turn_ordinal = 0 }; inference_telemetry = None
        ; wire_prompt_tokens = None; tool_surface } in
    let finalize finish turn_result () =
      Keeper_agent_run_receipt.finalize ~finish ~execution_scope:None ~config ~meta
        ~manifest_keeper_turn_id:n ~runtime_id ~keeper_visible_sandbox_root:place.base_path
        ~receipt_started_at:(Masc_domain.now_iso ())
        ~runtime_manifest_context:
          { manifest_keeper_name = keeper_name; manifest_trace_id = session_id
          ; manifest_keeper_turn_id = Some n }
        ~acc ~degraded_retry_hint:None ~turn_result ~run:Keeper_run_facts.none
        ~spend:[] ~settled_start:None () in
    let turn_result, result =
      Finish.with_run ~config ~keeper_name ~trace_id:session_id ~keeper_turn_id:n
        (fun finish ->
          Finish.enter_driver finish;
          Turn.around ~place ~turn_ref:(turn_ref n) ~runtime:runtime_id ~task:Log.No_task
            ~stimuli:[] ~succeeded:(fun (_, result) -> Turn_fsm_laws.Finish.succeeded result)
            (fun log ->
            let turn_result = run log in
            (* Reject only the receipt, leaving the manifest writable. *)
            let allow f = f () in
            let decline _ = Dated_jsonl.set_append_guard allow in
            if not append then Dated_jsonl.set_append_guard decline;
            let settled = Fun.protect ~finally:(fun () -> Dated_jsonl.set_append_guard allow)
                (finalize finish turn_result) in
            Finish.finish finish (fun () -> fail "second finish granted");
            turn_result, settled.result)) in
    let answer = mode = `Saved || mode = `Stale in
    check bool "outcome before the receipt" answer (Result.is_ok turn_result);
    check bool "may retire delivered invalidations" (answer && append)
      (Turn_fsm_laws.Finish.may_retire turn_result result);
    (match result with
     | Ok r ->
       check bool "only the confirmed answer succeeds" true (answer && append);
       check bool "operator disposition preserved" true (Option.is_some r.operator_disposition)
     | Error error when not answer ->
       check bool "original error" true (error == Result.get_error turn_result)
     | Error error ->
       check bool "missing publication" false append;
       match Keeper_internal_error.carried_masc_internal_error error with
       | Some (Receipt_persistence_failed _) -> ()
       | _ -> fail "expected receipt failure");
    let manifest = M.path_for_trace config ~keeper_name ~trace_id:session_id in
    let rows = In_channel.with_open_text manifest In_channel.input_lines
      |> List.map (fun line ->
        match M.decode_persisted_row (Yojson.Safe.from_string line) with
        | Ok (Active_row row) -> row
        | Ok (Unsupported_row _) | Error _ -> fail "invalid run manifest") in
    let last = match rows with
      | [row] when not append -> row
      | [row;last] when append && row.event = M.Receipt_appended -> last
      | _ -> fail "unexpected receipt notification or finish count" in
    check bool "one finish" true (last.event = M.Turn_finished);
    check (option int) "one turn" (Some n) last.keeper_turn_id;
    check string "run result" (if answer && append then "ok" else "error") last.status;
    check bool "receipt linked" append (Option.is_some last.links.receipt_path);
    check string "original turn" (if answer then "ok" else "error")
      Yojson.Safe.Util.(member "turn_result" last.decision |> to_string);
    check bool "report the actual append" append
      Yojson.Safe.Util.(member "receipt_append_ok" last.decision |> to_bool);
    (match Keeper_execution_receipt.read_latest_receipt config keeper_name with
     | Latest_receipt row ->
       check bool "append reported" true append;
       check bool "receipt contains the pre-append result" true
         (row.latest_outcome = if answer then `Ok else `Error)
     | No_receipt -> check bool "declined append" false append
     | Latest_receipt_undecodable _ | Receipt_store_unreadable _ ->
       fail "receipt unreadable");
    match log_lines place with
    | [Log_started _; Opened {turn_ref = opened; _}; Closed {outcome; _}] ->
      check bool "same opening" true (Ids.Turn_ref.equal (turn_ref n) opened);
      let expected : Log.outcome =
        match mode with
        | `Save_error -> Save_failed
        | `Stale -> Stale_save
        | `Provider_error -> Errored
        | `Saved -> if append then Completed else Errored in
      check (testable (Fmt.of_to_string outcome_text) ( = )) "log result" expected outcome
    | _ -> fail "one matching turn log end") ()
;;

let run_finalize_with_observation
      ?(arrange = fun _ _ -> ())
      ?(stop_reason = Runtime_agent.Completed { provider_turn_ordinal = 0 })
      (place : Recorder.place) ~runtime_observation =
  let open Masc in
  let module Finish = Keeper_turn_finish in
  let config = Workspace.default_config place.base_path in
  let meta =
    match
      Masc_test_deps.meta_of_json_fixture
        (`Assoc [ "name", `String keeper_name; "trace_id", `String session_id ])
    with
    | Ok value -> value
    | Error error -> fail error
  in
  let tool_surface : Keeper_agent_tool_surface.tool_surface_metrics =
    { turn_lane = Lane_tool_optional; config_root = ""; runtime_config_path = None }
  in
  let acc =
    Keeper_run_tools_hook_accumulator.create ~meta ~tool_surface
      ~turn_started:(Mtime_clock.now ())
  in
  let n = 12 and runtime_id = "test-runtime" in
  let requests =
    Keeper_turn_requests.create ~config ~keeper_name ~trace_id:meta.runtime.trace_id
      ~keeper_turn_id:n ~accumulator:acc ~built_tools:[] ~agent_cell:(ref None)
  in
  arrange acc requests;
  let turn_result : (Keeper_agent_result.run_result, Agent_core.Error.t) result =
    Ok
      { response_text = "done"
      ; turn_outcome = Keeper_turn_outcome.of_result_surface ~response_text:"done" stop_reason
      ; terminal_effect_receipt = None
      ; model_used = "model"
      ; runtime_id
      ; max_context = 1000
      ; prompt_metrics =
          Keeper_agent_prompt_metrics.build_prompt_metrics
            ~system_prompt:"" ~dynamic_context:"" ~user_message:""
      ; ctx_composition =
          { input_tokens = None
          ; input_provenance = None
          ; attribution = Not_measured Dispatch_not_reached
          }
      ; runtime_observation
      ; turn_count = 1
      ; final_agent_core_turn_ordinal = Runtime_agent.final_provider_turn_ordinal stop_reason
      ; usage = Inference_utils.zero_usage
      ; usage_reported = false
      ; usage_scope = Per_request
      ; tool_calls = []
      ; completion_contract_result = Completion_observation_unknown
      ; operator_disposition = None
      ; official_client_settlement = None
      ; history = None
      ; cooperative_boundary = None
      ; trace_ref = None
      ; run_validation = None
      ; stop_reason
      ; inference_telemetry = None
      ; wire_prompt_tokens = None
      ; tool_surface
      }
  in
  let run = { Keeper_run_facts.none with runtime = runtime_observation } in
  let settled =
    Finish.with_run ~config ~keeper_name ~trace_id:session_id ~keeper_turn_id:n
      (fun finish ->
         Finish.enter_driver finish;
         Keeper_agent_run_receipt.finalize ~finish ~execution_scope:None ~config ~meta
           ~manifest_keeper_turn_id:n ~runtime_id ~keeper_visible_sandbox_root:place.base_path
           ~receipt_started_at:(Masc_domain.now_iso ())
           ~runtime_manifest_context:
             { manifest_keeper_name = keeper_name
             ; manifest_trace_id = session_id
             ; manifest_keeper_turn_id = Some n
             }
           ~acc ~degraded_retry_hint:None ~turn_result ~run
           ~spend:[] ~settled_start:None ())
  in
  config, settled
;;

let test_final_receipt_evidence =
  in_workspace
  @@ fun place ->
  let open Masc in
  let module Requests = Keeper_turn_requests in
  let module Acc = Keeper_run_tools_hook_accumulator in
  let host = "상태" and outside = "recall" in
  let assembly =
    Keeper_context_assembly.assemble ~dynamic_context_partition:None
      ~existing_extra_system_context:None
      ~blocks:[ Prompt_block_id.Temporal_summary, host; Prompt_block_id.Memory_os_recall, outside ]
  in
  let arrange acc requests =
    let issue () = Acc.record_assembly acc ~prompt_blocks:[] assembly in
    let measured label bytes =
      check (option int) label bytes acc.injected_context_bytes
    in
    let handoff transmitted =
      Requests.note_handed_to_client requests ~runtime_id:"test-runtime" ~tools:[] ~transmitted
    in
    let carrier = { (message System host) with origin = System_context } in
    let sent = Keeper_official_client_host.Whole_input_transmitted [ carrier ] in
    issue ();
    measured "assembly alone" None;
    handoff sent;
    measured "only the handed-off content counts" (Some (String.length host));
    handoff Held_by_client_session;
    measured "held history is unobserved" None;
    handoff sent;
    issue ();
    measured "next assembly clears the previous handoff" None;
    handoff (Whole_input_transmitted [ carrier; carrier ]);
    measured "ambiguous carriers" None;
    handoff (Whole_input_transmitted [ { carrier with content = [ Text "" ] } ]);
    measured "an observed empty carrier is distinguishable" (Some 0);
    Requests.begin_attempt requests
      { routing_run_id = "route"; runtime_id = "test-runtime"; model = None; lane_attempt_index = 1
      ; checkpoint_owner = Masc_agent_core; supports_request_only_context = true
      ; retains_outside_in_history = false; tool_result_inline_ceiling_bytes = 1024
      ; tool_surface_enabled = false; usage_report = Each_agent_core_response };
    measured "another runtime cannot inherit a measurement" None;
    issue ();
    let projected =
      [ message User "a conversation is outside this measurement"
      ; { (message User outside) with origin = Outside_context }
      ; { (message User ("[system context] " ^ host)) with origin = System_context } ]
    in
    (match Requests.project requests (fun messages -> Ok messages) projected with
     | Error err -> fail (Agent_core.Error.to_string err)
     | Ok _ -> ());
    measured "projection is before handoff" None;
    let sent projected_messages =
      Requests.note_sent requests ~runtime_id:"test-runtime" ~body_bytes:271
        ~serialized:None ~projected_messages
    in
    sent (Some projected);
    measured "two typed carriers" (Some (String.length ("[system context] " ^ host ^ outside)));
    sent None;
    measured "request size cannot substitute for unobserved messages" None;
    sent (Some projected)
  in
  let stop_reason =
    Runtime_agent.Rolled_over
      { turns_used = 1; provider_turn_ordinal = 0; peak_tokens = 900; input_limit = 880 }
  in
  let config, _ = run_finalize_with_observation ~stop_reason ~arrange place ~runtime_observation:None in
  match Keeper_execution_receipt.latest_json config keeper_name with
  | None -> fail "expected the committed receipt"
  | Some json ->
    let open Yojson.Safe.Util in
    check string "returned run yielded without an answer callback" "checkpoint"
      (json |> member "terminal_reason_code" |> to_string);
    check string "actual rollover" "rolled_over:1" (json |> member "stop_reason" |> to_string);
    check int "the run supplies the turn count" 1 (json |> member "agent_core_turn_count" |> to_int);
    check int "assembled carrier" (String.length (host ^ "\n\n" ^ outside))
      (json |> member "extra_system_context_computed_size" |> to_int);
    check int "handed-off carriers" (String.length ("[system context] " ^ host ^ outside))
      (json |> member "extra_system_context_injected_size" |> to_int)
;;

let test_finalize_evaluates_operator_disposition_once =
  in_workspace
  @@ fun place ->
  let open Masc in
  App_log.set_level App_log.Info;
  let unmapped_metric = Keeper_metrics.(to_string ReceiptUnmappedDisposition) in
  let failures_metric = Keeper_metrics.(to_string ExecutionReceiptFailures) in
  let failure_labels =
    [ "keeper", keeper_name
    ; "site", Keeper_execution_receipt_failure_site.(to_label Unmapped_disposition)
    ]
  in
  let unmapped_before = Otel_metric_store.metric_value_or_zero unmapped_metric () in
  let failures_before =
    Otel_metric_store.metric_value_or_zero failures_metric ~labels:failure_labels ()
  in
  let since_seq = (App_log.Ring.bounds ()).total - 1 in
  let config, settled = run_finalize_with_observation place ~runtime_observation:None in
  (match settled.result with
   | Ok r ->
     check bool "unmapped disposition propagated to run_result" true
       (r.operator_disposition
        = Some
            { Keeper_agent_result.disposition = Keeper_execution_receipt.Disp_unknown
            ; reason = Keeper_execution_receipt.Reason_unmapped_runtime_state
            })
   | Error err -> fail (Agent_core.Error.to_string err));
  let unmapped_after = Otel_metric_store.metric_value_or_zero unmapped_metric () in
  let failures_after =
    Otel_metric_store.metric_value_or_zero failures_metric ~labels:failure_labels ()
  in
  check (float 0.0) "ReceiptUnmappedDisposition incremented once on finalize"
    (unmapped_before +. 1.0) unmapped_after;
  check (float 0.0) "ExecutionReceiptFailures incremented once on finalize"
    (failures_before +. 1.0) failures_after;
  let unmapped_warns =
    App_log.Ring.recent ~since_seq ~module_filter:"Keeper" ~order:`Oldest_first ()
    |> List.filter (fun (entry : App_log.Ring.entry) ->
      entry.level = App_log.Warn
      && String.starts_with ~prefix:"operator_disposition: unmapped" entry.message)
  in
  check int "operator_disposition unmapped warning logged once on finalize"
    1 (List.length unmapped_warns);
  match Keeper_execution_receipt.latest_json config keeper_name with
  | None -> fail "expected committed receipt row"
  | Some json ->
    check bool "persisted receipt carries matching unmapped disposition" true
      (Keeper_execution_receipt.receipt_operator_disposition json
       = Some
           ( Keeper_execution_receipt.Disp_unknown
           , Keeper_execution_receipt.Reason_unmapped_runtime_state ))
;;

let test_finalize_classifies_recovered_multi_attempt_turn_as_healthy =
  in_workspace
  @@ fun place ->
  let open Masc in
  App_log.set_level App_log.Info;
  let capture =
    Runtime_observation.create_attempt_capture
      ~runtime_id:"test-runtime" ~keeper_name ~turn_id:12 ()
  in
  Runtime_observation.record_attempt_terminal capture
    ~latency_ms:(Some 15) ~error:(Some "transient error");
  Runtime_observation.record_attempt_terminal capture
    ~latency_ms:(Some 20) ~error:None;
  let recovered =
    Runtime_observation.runtime_observation_of_capture
      ~selected_model:(Some "model")
      ~attempt_details_source:"runtime_agent_transport"
      ~capture ()
    |> fun obs ->
    Runtime_observation.record_host_acceptance
      ~keeper_name ~turn_id:12 obs Runtime_observation.Accepted
  in
  let unmapped_metric = Keeper_metrics.(to_string ReceiptUnmappedDisposition) in
  let failures_metric = Keeper_metrics.(to_string ExecutionReceiptFailures) in
  let failure_labels =
    [ "keeper", keeper_name
    ; "site", Keeper_execution_receipt_failure_site.(to_label Unmapped_disposition)
    ]
  in
  let unmapped_before = Otel_metric_store.metric_value_or_zero unmapped_metric () in
  let failures_before =
    Otel_metric_store.metric_value_or_zero failures_metric ~labels:failure_labels ()
  in
  let since_seq = (App_log.Ring.bounds ()).total - 1 in
  let config, settled =
    run_finalize_with_observation place ~runtime_observation:(Some recovered)
  in
  (match settled.result with
   | Ok r ->
     check bool "recovered multi-attempt turn settles as healthy" true
       (r.operator_disposition
        = Some
            { Keeper_agent_result.disposition = Keeper_execution_receipt.Disp_pass
            ; reason = Keeper_execution_receipt.Reason_healthy
            })
   | Error err -> fail (Agent_core.Error.to_string err));
  let unmapped_after = Otel_metric_store.metric_value_or_zero unmapped_metric () in
  let failures_after =
    Otel_metric_store.metric_value_or_zero failures_metric ~labels:failure_labels ()
  in
  check (float 0.0) "recovered turn does not increment ReceiptUnmappedDisposition"
    unmapped_before unmapped_after;
  check (float 0.0) "recovered turn does not increment ExecutionReceiptFailures"
    failures_before failures_after;
  let unmapped_warns =
    App_log.Ring.recent ~since_seq ~module_filter:"Keeper" ~order:`Oldest_first ()
    |> List.filter (fun (entry : App_log.Ring.entry) ->
      entry.level = App_log.Warn
      && String.starts_with ~prefix:"operator_disposition: unmapped" entry.message)
  in
  check int "recovered turn logs no unmapped disposition warning" 0 (List.length unmapped_warns);
  match Keeper_execution_receipt.latest_json config keeper_name with
  | None -> fail "expected committed receipt row"
  | Some json ->
    check bool "persisted receipt carries healthy disposition" true
      (Keeper_execution_receipt.receipt_operator_disposition json
       = Some
           ( Keeper_execution_receipt.Disp_pass
           , Keeper_execution_receipt.Reason_healthy ));
    let runtime = Yojson.Safe.Util.member "runtime" json in
    check (option string) "persisted runtime outcome is completed"
      (Some (Keeper_execution_receipt.runtime_outcome_to_string
               Keeper_execution_receipt.Runtime_completed))
      (Json_util.assoc_string_opt "outcome" runtime)
;;

(* [around] closes the log before the turn switch and the guard
   release their resources. [with_run] observes the exception left
   after both switches have unwound. *)
let test_interrupted_histories mode =
  in_workspace @@ fun place ->
  let module Finish = Masc.Keeper_turn_finish in
  let module Manifest = Masc.Keeper_runtime_manifest in
  let config = Masc.Workspace.default_config place.base_path in
  let n = 17 in
  let path = Manifest.path_for_trace config ~keeper_name ~trace_id:session_id in
  let receipt_path = Manifest.execution_receipt_path_for_today config ~keeper_name in
  let shutdown = Masc.Keeper_owner_signals.Stop_active_child in
  let together causes =
    Eio.Exn.Multiple (List.map (fun e -> e, Printexc.get_callstack 1) causes) in
  let cause = match mode with
    | `Shutdown | `Release_broke | `Release_stop -> shutdown
    | `Finalizer -> Fun.Finally_raised shutdown
    | `Combined -> together [shutdown; Eio.Cancel.Cancelled shutdown]
    | `Operator -> Masc.Keeper_registry_types.Operator_interrupt
    | `After_finish | `Release_over_cancel -> Eio.Cancel.Cancelled shutdown
    | `Mixed -> together [shutdown; Turn_broke]
    | `Outer_cancel -> Eio.Cancel.Cancelled (together [shutdown; Turn_broke])
    | `Wrapped_cancel -> Fun.Finally_raised (Eio.Cancel.Cancelled Turn_broke)
  in
  (match Finish.with_run ~config ~keeper_name ~trace_id:session_id ~keeper_turn_id:n
    (fun finish ->
      Eio_guard.protect ~finally:ignore @@ fun () ->
      Eio.Switch.run @@ fun sw ->
      Eio.Switch.on_release sw (fun () ->
        if mode = `Release_stop then raise (Fun.Finally_raised shutdown);
        if mode = `Release_broke || mode = `Release_over_cancel then raise Turn_broke);
      Eio_context.with_turn_switch sw @@ fun () ->
      turn place n (fun log ->
        Finish.enter_driver finish;
        Finish.published finish ~runtime_id:"settled" ~receipt_path;
        Finish.attempt finish ~runtime_id:"late";
        if mode = `After_finish then
          Finish.finish finish (fun () ->
            Manifest.make ~keeper_name ~trace_id:session_id ~keeper_turn_id:n
              ~event:Manifest.Turn_finished ~runtime_id:"settled" ~receipt_path ~status:"ok" ()
            |> Manifest.append_best_effort config);
        if mode = `Finalizer then Turn.note_closing_save log Failed;
        raise cause))
   with
   | (_ : (unit, string) result) -> fail "the cut was swallowed"
   | exception Eio.Exn.Multiple members when mode = `Release_broke ->
     List.iter (fun e ->
       check bool "both failures are visible" true
         (List.exists (fun (exn, _) -> exn == e) members)) [shutdown; Turn_broke]
   | exception (Eio.Exn.Multiple _ as actual) when mode = `Release_stop ->
     check bool "both exceptions are owner stops" true
       (Masc.Keeper_turn_fsm.interruption actual = Some Shutdown)
   | exception Turn_broke when mode = `Release_over_cancel -> ()
   | exception actual ->
     check bool "unchanged propagation" true
       (mode <> `Release_stop && mode <> `Release_broke && mode <> `Release_over_cancel
        && actual == cause));
  let ordinary = mode = `Mixed || mode = `Wrapped_cancel in
  if ordinary || mode = `Release_broke || mode = `Release_over_cancel then
    check bool "no cancellation finish for a non-stop exit" false (Sys.file_exists path)
  else (
    let manifest = match In_channel.with_open_text path In_channel.input_lines with
      | [line] ->
        (match Manifest.decode_persisted_row (Yojson.Safe.from_string line) with
         | Ok (Active_row row) -> row
         | Ok (Unsupported_row _) | Error _ -> fail "invalid manifest finish")
      | _ -> fail "expected exactly one manifest finish" in
    check bool "one finish" true (manifest.event = Manifest.Turn_finished);
    check (option int) "same turn" (Some n) manifest.keeper_turn_id;
    check string "same trace" session_id manifest.trace_id;
    check string "preserve a prior finish"
      (if mode = `After_finish then "ok" else "cancelled") manifest.status;
    check (option string) "receipt survives a late candidate"
      (Some receipt_path) manifest.links.receipt_path);
  match log_lines place with
  | [Log_started _; Opened {turn_ref = opened; _}; Closed {outcome; _}] ->
    check bool "matching admission" true (Ids.Turn_ref.equal (turn_ref n) opened);
    check string "turn log exit"
      (if ordinary then "errored" else "cancelled") (outcome_text outcome)
  | _ -> fail "expected one admission and its close"
;;

let test_every_way_out_writes_one_end =
  in_workspace
  @@ fun place ->
  let (_ : (unit, string) result) = turn place 1 (fun (_ : Turn.t) -> Error "the provider failed") in
  (match turn place 2 (fun (_ : Turn.t) -> raise Turn_broke) with
   | (_ : (unit, string) result) -> fail "the exception did not leave"
   | exception Turn_broke -> ());
  (* The turn's fiber is cancelled while its body runs. *)
  (match
     Eio.Cancel.sub (fun context ->
       turn place 3 (fun (_ : Turn.t) ->
         Eio.Cancel.cancel context Turn_broke;
         Eio.Fiber.check ();
         Ok ()))
   with
   | (_ : (unit, string) result) -> fail "the cancellation did not leave"
   | exception Eio.Cancel.Cancelled _ -> ());
  let (_ : (unit, string) result) =
    turn place 4 (fun turn ->
      Turn.note_closing_save turn Failed;
      Error "the save failed")
  in
  let (_ : (unit, string) result) =
    turn place 5 (fun turn ->
      Turn.note_closing_save turn Stale;
      Ok ())
  in
  check string "one end for each turn, named by how it ended"
    "started at 0\n\
     opened 1 at 0\n\
     closed errored at 0, before [], own []\n\
     opened 2 at 0\n\
     closed errored at 0, before [], own []\n\
     opened 3 at 0\n\
     closed cancelled at 0, before [], own []\n\
     opened 4 at 0\n\
     closed save failed at 0, before [], own []\n\
     opened 5 at 0\n\
     closed stale save at 0, before [], own []"
    (log_text place)
;;

(* A turn that saved in its middle and ended without its closing save, on
   each way out. Its end closes what it saved: its line names those messages
   as its own and the next turn's baseline lies after them. *)
let test_an_end_without_a_closing_save_closes_what_the_turn_saved =
  in_workspace
  @@ fun place ->
  let history = ref [] in
  let (_ : (unit, string) result) =
    turn place 1 (fun turn ->
      history := open_save place turn 1 !history;
      Error "the provider failed")
  in
  (match
     turn place 2 (fun turn ->
       history := open_save place turn 2 !history;
       raise Turn_broke)
   with
   | (_ : (unit, string) result) -> fail "the exception did not leave"
   | exception Turn_broke -> ());
  (match
     Eio.Cancel.sub (fun context ->
       turn place 3 (fun turn ->
         history := open_save place turn 3 !history;
         Eio.Cancel.cancel context Turn_broke;
         Eio.Fiber.check ();
         Ok ()))
   with
   | (_ : (unit, string) result) -> fail "the cancellation did not leave"
   | exception Eio.Cancel.Cancelled _ -> ());
  check int "no message is left open" 0 (open_messages place);
  let (_ : (unit, string) result) = turn place 4 (fun (_ : Turn.t) -> Ok ()) in
  check string "each turn names what it saved, and the next one starts after it"
    "started at 0\n\
     opened 1 at 0\n\
     closed errored at 2, before [], own [0+2]\n\
     opened 2 at 2\n\
     closed errored at 4, before [], own [0+2]\n\
     opened 3 at 4\n\
     closed cancelled at 6, before [], own [0+2]\n\
     opened 4 at 6\n\
     closed completed at 6, before [], own []"
    (log_text place)
;;

(* Open messages the turn did not say it saved are not the turn's to close:
   an input put there, by a writer that is not the turn, for a turn that has
   yet to take it. *)
let test_an_end_leaves_open_what_the_turn_did_not_save =
  in_workspace
  @@ fun place ->
  save place ~boundary:Objects.Turn_continues ~turn_count:1 (turn_messages 1);
  let (_ : (unit, string) result) = turn place 1 (fun (_ : Turn.t) -> Error "the provider failed") in
  check int "the input is still open" 2 (open_messages place);
  check string "the line names no message"
    "started at 0\nopened 1 at 0\nclosed errored at 0, before [], own []" (log_text place)
;;

(* A chat operation can resume from its checkpoint, after a failure that
   passes with time or in the process that starts next. The turn that resumes
   opens after its input and may add no message, so whichever way such a turn
   ends, its end leaves what it saved open. The closing save of the turn that
   completes the operation names the messages as its own. *)
let test_the_turn_of_an_operation_that_can_resume =
  in_workspace
  @@ fun place ->
  let history = ref [] in
  let (_ : (unit, string) result) =
    turn place 1 (fun turn ->
      Turn.note_resumable_operation turn;
      history := open_save place turn 1 !history;
      Error "the provider failed")
  in
  (match
     turn place 2 (fun turn ->
       Turn.note_resumable_operation turn;
       history := open_save place turn 2 !history;
       raise Turn_broke)
   with
   | (_ : (unit, string) result) -> fail "the exception did not leave"
   | exception Turn_broke -> ());
  check int "what the turns saved is still open" 4 (open_messages place);
  let (_ : (unit, string) result) =
    turn place 3 (fun turn ->
      Turn.note_resumable_operation turn;
      history := !history @ turn_messages 3;
      save place ~boundary:Objects.Turn_closes ~turn_count:3 !history;
      Turn.note_closing_save turn Saved;
      Ok ())
  in
  check string "the turn that completes names the messages as its own"
    "started at 0\n\
     opened 1 at 0\n\
     closed errored at 0, before [], own []\n\
     opened 2 at 0\n\
     closed errored at 0, before [], own []\n\
     opened 3 at 0\n\
     closed completed at 6, before [], own [0+6]"
    (log_text place)
;;

type retry_boundary =
  | Unrecorded_client
  | More_work
  | Failed_exit
  | Replaced_checkpoint
  | Other_open_input

let test_preserve_retry_input boundary =
  in_workspace
  @@ fun place ->
  let instruction =
    Agent_core.Types.make_message ~role:User ~origin:Recovery_instruction [ Text "Continue" ] in
  let messages = match boundary with
    | Other_open_input -> [message User "Still waiting"; instruction]
    | Unrecorded_client | More_work | Failed_exit | Replaced_checkpoint -> [instruction] in
  save place ~boundary:Objects.Turn_continues ~turn_count:1 messages;
  let snapshot () =
    match Store.load_agent_core_exact_snapshot ~session_dir:place.session_dir ~session_id with
    | Ok snapshot -> snapshot
    | Error _ -> fail "read the admitted history"
  in
  let expected = Store.exact_snapshot_reference (snapshot ()) in
  let file = Store.agent_core_checkpoint_path ~session_dir:place.session_dir ~session_id in
  let installed = ref None in
  let result =
    turn place 2 (fun log ->
      Turn.note_resumable_operation log;
      if boundary <> Unrecorded_client then Turn.note_settled_client log;
      if boundary <> More_work then Turn.note_answered_retry log expected;
      if boundary = Replaced_checkpoint then
        save place ~boundary:Objects.Turn_continues ~turn_count:2 messages;
      installed := Some (Fs_compat.load_file file);
      if boundary = Failed_exit then Error "client did not finish" else Ok ())
  in
  check bool "preserve the original exit" (boundary <> Failed_exit) (Result.is_ok result);
  check int "the next turn can still take these inputs" (List.length messages) (open_messages place);
  check bool "the open history was not rewritten" true
    (!installed = Some (Fs_compat.load_file file));
  match List.rev (log_lines place) with
  | Log.Closed { own = []; after; _ } :: _ ->
    check int "the read position did not advance" 0 after.closed_messages
  | _ -> fail "an unrelated or unfinished turn cannot own an open instruction"
;;

(* The save at the turn's end cannot write its bundle: neither a new
   directory of the object store nor a file in one it has. The turn's line
   says its closing save failed, the failure is counted, and the messages
   stay open for the next save that closes. *)
let test_a_save_at_the_end_that_fails =
  in_workspace
  @@ fun place ->
  let counted = open_close_failures () in
  let objects = Filename.concat place.session_dir Masc.Keeper_checkpoint_object_store.dirname in
  let set_mode mode =
    Sys.readdir objects
    |> Array.to_list
    |> List.map (Filename.concat objects)
    |> List.filter Sys.is_directory
    |> List.iter (fun shard -> Unix.chmod shard mode);
    Unix.chmod objects mode
  in
  let history = ref [] in
  let answer =
    Fun.protect
      ~finally:(fun () ->
        Unix.chmod objects 0o700;
        set_mode 0o700)
      (fun () ->
         turn place 1 (fun turn ->
           history := open_save place turn 1 !history;
           set_mode 0o500;
           Error "the provider failed"))
  in
  check (result unit string) "the turn's answer is the body's" (Error "the provider failed") answer;
  check (float 0.0) "the failure is counted" (counted +. 1.0) (open_close_failures ());
  check int "the messages are still open" 2 (open_messages place);
  let (_ : (unit, string) result) =
    turn place 2 (fun turn ->
      save place ~boundary:Objects.Turn_closes ~turn_count:2 (!history @ turn_messages 2);
      Turn.note_closing_save turn Saved;
      Ok ())
  in
  check string "the turn that closes next names them as its own"
    "started at 0\n\
     opened 1 at 0\n\
     closed save failed at 0, before [], own []\n\
     opened 2 at 0\n\
     closed completed at 4, before [], own [0+4]"
    (log_text place)
;;

(* A turn whose admission the log could not take has no line, and its end
   closes what it saved all the same: the log that starts next starts after
   those messages. *)
let test_a_turn_not_in_the_log_closes_what_it_saved =
  in_workspace
  @@ fun place ->
  Fs_compat.save_file place.keepers_dir "not a directory";
  let at_admission = failures "admission" in
  let (_ : (unit, string) result) =
    turn place 1 (fun turn ->
      let (_ : Agent_core.Types.message list) = open_save place turn 1 [] in
      Error "the provider failed")
  in
  check (float 0.0) "the admission is counted" (at_admission +. 1.0) (failures "admission");
  check int "no message is left open" 0 (open_messages place);
  Unix.unlink place.keepers_dir;
  let (_ : (unit, string) result) = turn place 2 (fun (_ : Turn.t) -> Ok ()) in
  check string "the log starts after them"
    "started at 2\nopened 2 at 2\nclosed completed at 2, before [], own []" (log_text place)
;;

(* The driver reads where a request starts from these lines
   ([Keeper_turn_continuity.turn_starts]). Turns that saved and
   failed each end a unit after their messages, so the next turn's request
   has only its own input above the boundary, however many turns failed
   before it. *)
let test_the_next_request_starts_after_the_failed_turns =
  in_workspace
  @@ fun place ->
  let config = Masc.Workspace.default_config place.base_path in
  let place : Recorder.place =
    { place with keepers_dir = Masc.Workspace.keepers_runtime_dir config }
  in
  let boundary_after history =
    let next = history @ [ message User "a asks again" ] in
    match
      (Keeper_turn_continuity.turn_starts ~config ~keeper_name ~trace_id:session_id
         ~openings:(Runtime_model_input_tail_window.openings next))
        .Keeper_turn_continuity.boundary
    with
    | Masc.Keeper_carried_front.Turn_boundary { end_atom } -> end_atom
    | Masc.Keeper_carried_front.Turn_boundary_unknown { reason } ->
      failf "the boundary is unknown: %s" reason
  in
  let atoms messages = snd (Runtime_model_input_tail_window.annotate messages) in
  let fail_after_saving n history =
    let saved = ref history in
    let (_ : (unit, string) result) =
      turn place n (fun turn ->
        saved := open_save place turn n history;
        Error "the provider failed")
    in
    !saved
  in
  let history = fail_after_saving 1 [] in
  check int "after one failed turn" (atoms history) (boundary_after history);
  let history = fail_after_saving 3 (fail_after_saving 2 history) in
  check int "after three failed turns" (atoms history) (boundary_after history)
;;

(* RFC turn-rolls-over-when-one-turn-overflows-the-window, D3 and D4. The
   turn that rolled over closes its messages up to its last round and its
   [Closed] says rolled over. The next request's boundary is that round's
   first atom, so the round goes as the next turn's own. The turn that
   continues the work opens on it, closes it with its own messages, and the
   boundary moves past it. *)
let test_rollover ~all_saved =
  in_workspace
  @@ fun place ->
  let config = Masc.Workspace.default_config place.base_path in
  let place : Recorder.place =
    { place with keepers_dir = Masc.Workspace.keepers_runtime_dir config }
  in
  let boundary_of messages =
    match
      (Keeper_turn_continuity.turn_starts ~config ~keeper_name ~trace_id:session_id
         ~openings:(Runtime_model_input_tail_window.openings messages))
        .Keeper_turn_continuity.boundary
    with
    | Masc.Keeper_carried_front.Turn_boundary { end_atom } -> end_atom
    | Masc.Keeper_carried_front.Turn_boundary_unknown { reason } ->
      failf "the boundary is unknown: %s" reason
  in
  let atoms messages = snd (Runtime_model_input_tail_window.annotate messages) in
  let history =
    ok_or_fail "turn 1"
      (turn place 1 (fun turn ->
         let history = save_turns place ~first:1 ~last:1 [] in
         Turn.note_closing_save turn Saved;
         Ok history))
  in
  let asked = history @ [ message User "a asks 2" ] in
  let last_round = [ message Assistant "a calls 2"; message User "a reads 2" ] in
  let rolled = asked @ [ message Assistant "a calls 1"; message User "a reads 1" ] @ last_round in
  let open_from = List.length rolled - List.length last_round in
  ok_or_fail "turn 2"
    (turn place 2 (fun turn ->
       save place ~boundary:Objects.Turn_continues ~turn_count:2
         (if all_saved then rolled else asked);
       Turn.note_open_save turn;
       save place ~boundary:(Objects.Turn_closes_before { open_from }) ~turn_count:2 rolled;
       Turn.note_closing_save turn Saved_leaving_last_round_open;
       Ok ()));
  check int "the last round stays open" (List.length last_round) (open_messages place);
  (match List.rev (log_lines place) with
   | Log.Closed { outcome = Rolled_over; after; _ } :: (_ : Log.line list) ->
     check int "the rolled-over turn closes before its last round" open_from
       after.closed_messages
   | (_ : Log.line list) -> failf "the turn's end is not a rolled-over Closed:\n%s" (log_text place));
  let boundary = boundary_of rolled in
  check int "the next request's boundary is the last round's first atom"
    (Runtime_model_input_tail_window.first_atom_at_or_after rolled ~message_index:open_from)
    boundary;
  check bool "the last round lies past the boundary" true (boundary < atoms rolled);
  let continued = rolled @ [ message Assistant "a answers 2" ] in
  ok_or_fail "turn 3"
    (turn place 3 (fun turn ->
       save place ~boundary:Objects.Turn_closes ~turn_count:3 continued;
       Turn.note_closing_save turn Saved;
       Ok ()));
  check int "the continuing turn closes the last round" 0 (open_messages place);
  (match List.rev (log_lines place) with
   | Log.Closed { outcome = Completed; after; _ }
     :: Log.Opened { baseline; _ }
     :: (_ : Log.line list) ->
     check int "the continuing turn opens on the last round" open_from baseline.closed_messages;
     check int "and closes every message" (List.length continued) after.closed_messages
   | (_ : Log.line list) -> failf "the continuing turn's lines:\n%s" (log_text place));
  check int "the boundary moves past the last round" (atoms continued)
    (boundary_of (continued @ [ message User "a asks 3" ]))
;;

let test_temporary_reply_is_withdrawn =
  in_workspace
  @@ fun place ->
  let (_ : (unit, string) result) =
    turn place 1 (fun turn ->
      let messages = turn_messages 1 in
      save place ~boundary:Objects.Turn_continues ~turn_count:1 messages;
      Turn.note_open_save turn;
      let before = Keeper_turn_driver_try_provider.For_testing.checkpoint_before_incomplete_response in
      match before (checkpoint ~turn_count:1 messages) with
      | None -> fail "last assistant answer should be withdrawn"
      | Some cut ->
        check int "the input survived" 1 (List.length cut.messages);
        check bool "a user message cannot be withdrawn" true (Option.is_none (before cut));
        save place ~boundary:Objects.Turn_continues ~turn_count:1 cut.messages;
        Turn.note_open_save turn;
        Error "rejected max_tokens")
  in
  check string "a refused temporary answer cannot enter the committed turn"
    "started at 0\nopened 1 at 0\nclosed errored at 1, before [], own [0+1]" (log_text place)
;;

(* The log cannot take the turn's lines. The turn runs, and its answer and
   its saves are what they would have been. *)
let test_a_turn_the_log_cannot_take =
  in_workspace
  @@ fun place ->
  let head = Store.agent_core_checkpoint_path ~session_dir:place.session_dir ~session_id in
  let at_admission = failures "admission" in
  let at_end = failures "end" in
  Fs_compat.save_file head "not a head";
  let answer = turn place 1 (fun (_ : Turn.t) -> Ok "ran") in
  check (result string string) "the turn ran" (Ok "ran") answer;
  check int "no line" 0 (List.length (log_lines place));
  check (float 0.0) "the admission is counted" (at_admission +. 1.0) (failures "admission");
  check (float 0.0) "a turn that is not in the log has no end to fail" at_end (failures "end");
  (* The admission is written, and the end is not. *)
  Unix.unlink head;
  let answer =
    turn place 2 (fun (_ : Turn.t) ->
      Fs_compat.save_file head "not a head";
      Ok "ran again")
  in
  check (result string string) "the answer is the body's" (Ok "ran again") answer;
  check string "the turn stays open in the log" "started at 0\nopened 2 at 0" (log_text place);
  check (float 0.0) "the end is counted" (at_end +. 1.0) (failures "end");
  (* The next turn closes it. *)
  Unix.unlink head;
  let (_ : (unit, string) result) = turn place 3 (fun (_ : Turn.t) -> Ok ()) in
  check string "the next admission closes the turn that could not"
    "started at 0\n\
     opened 2 at 0\n\
     closed close missing at 0, before [], own []\n\
     opened 3 at 0\n\
     closed completed at 0, before [], own []"
    (log_text place)
;;

(* A Keeper is deleted and made again under the same name while the process
   lives: its directory is gone when the next turn writes. *)
let test_a_keeper_directory_that_was_removed =
  in_workspace
  @@ fun place ->
  let (_ : (unit, string) result) = turn place 1 (fun (_ : Turn.t) -> Ok ()) in
  Fs_compat.remove_tree place.keepers_dir;
  let at_admission = failures "admission" in
  let (_ : (unit, string) result) = turn place 2 (fun (_ : Turn.t) -> Ok ()) in
  check (float 0.0) "the admission is written" at_admission (failures "admission");
  check string "the log starts again in a new directory"
    "started at 0\nopened 2 at 0\nclosed completed at 0, before [], own []"
    (log_text place);
  (* The directory goes away while a turn runs: the turn's end finds a log
     that does not show it open. Nothing is written, and it is counted. *)
  let at_end = failures "end" in
  let (_ : (unit, string) result) =
    turn place 3 (fun (_ : Turn.t) ->
      Fs_compat.remove_tree place.keepers_dir;
      Ok ())
  in
  check (float 0.0) "an end with no open turn to close is counted" (at_end +. 1.0)
    (failures "end");
  check bool "and no log is made for it" false (Sys.file_exists place.keepers_dir)
;;

let () =
  run "keeper_turn_log_turn"
    [ ( "values"
      , [ test_case "the label of an end" `Quick test_the_label_of_an_end
        ; test_case "every kind of queue entry has a line type" `Quick
            test_every_kind_of_queue_entry
        ] )
    ; ( "around"
      , [ test_case "a turn that completes" `Quick test_a_turn_that_completes
        ; test_case "a turn names what woke it" `Quick test_a_turn_names_what_woke_it
        ; test_case "every way out writes one end" `Quick test_every_way_out_writes_one_end
        ; test_case "confirmed answer" `Quick (test_returned_histories `Saved ~append:true)
        ; test_case "unconfirmed answer" `Quick (test_returned_histories `Saved ~append:false)
        ; test_case "recorded error" `Quick (test_returned_histories `Provider_error ~append:true)
        ; test_case "error and failed receipt" `Quick (test_returned_histories `Provider_error ~append:false)
        ; test_case "closing save fails the turn" `Quick (test_returned_histories `Save_error ~append:true)
        ; test_case "stale save and confirmed reply" `Quick (test_returned_histories `Stale ~append:true)
        ; test_case "stale save and declined receipt" `Quick (test_returned_histories `Stale ~append:false)
        ; test_case "final receipt follows the actual handoff and stop" `Quick
            test_final_receipt_evidence
        ; test_case "finalize evaluates operator_disposition once on commit" `Quick
            test_finalize_evaluates_operator_disposition_once
        ; test_case "finalize classifies recovered multi-attempt turn as completed and healthy"
            `Quick test_finalize_classifies_recovered_multi_attempt_turn_as_healthy
        ; test_case "shutdown reaches both histories" `Quick (test_interrupted_histories `Shutdown)
        ; test_case "wrapped shutdown outranks a failed save" `Quick (test_interrupted_histories `Finalizer)
        ; test_case "combined shutdown" `Quick (test_interrupted_histories `Combined)
        ; test_case "operator interruption" `Quick (test_interrupted_histories `Operator)
        ; test_case "late stop leaves the manifest closed" `Quick (test_interrupted_histories `After_finish)
        ; test_case "combined with a real failure" `Quick (test_interrupted_histories `Mixed)
        ; test_case "shutdown plus failed release" `Quick (test_interrupted_histories `Release_broke)
        ; test_case "two owner stops across release" `Quick (test_interrupted_histories `Release_stop)
        ; test_case "failed release over cancellation" `Quick (test_interrupted_histories `Release_over_cancel)
        ; test_case "top-level cancellation" `Quick (test_interrupted_histories `Outer_cancel)
        ; test_case "non-owner cancellation in a finalizer" `Quick (test_interrupted_histories `Wrapped_cancel)
        ; test_case "an end without a closing save closes what the turn saved" `Quick
            test_an_end_without_a_closing_save_closes_what_the_turn_saved
        ; test_case "an end leaves open what the turn did not save" `Quick
            test_an_end_leaves_open_what_the_turn_did_not_save
        ; test_case "the turn of an operation that can resume" `Quick
            test_the_turn_of_an_operation_that_can_resume
        ; test_case "no client ledger entry preserves the retry" `Quick
            (test_preserve_retry_input Unrecorded_client)
        ; test_case "a nonterminal client answer preserves the retry" `Quick
            (test_preserve_retry_input More_work)
        ; test_case "a failed turn preserves the retry" `Quick
            (test_preserve_retry_input Failed_exit)
        ; test_case "a later checkpoint keeps its own open input" `Quick
            (test_preserve_retry_input Replaced_checkpoint)
        ; test_case "a retry cannot close a different question beside it" `Quick
            (test_preserve_retry_input Other_open_input)
        ; test_case "a save at the end that fails" `Quick test_a_save_at_the_end_that_fails
        ; test_case "a turn not in the log closes what it saved" `Quick
            test_a_turn_not_in_the_log_closes_what_it_saved
        ; test_case "the next request starts after the failed turns" `Quick
            test_the_next_request_starts_after_the_failed_turns
        ; test_case "a turn that rolled over leaves its last round to the next turn" `Quick
            (test_rollover ~all_saved:false)
        ; test_case "rollover after the whole open round was saved" `Quick
            (test_rollover ~all_saved:true)
        ; test_case "withdraw only the temporary reply" `Quick test_temporary_reply_is_withdrawn
        ; test_case "a turn the log cannot take" `Quick test_a_turn_the_log_cannot_take
        ; test_case "a Keeper directory that was removed" `Quick
            test_a_keeper_directory_that_was_removed
        ] )
    ]
;;
