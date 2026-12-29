(* A new executable for each stage. The caller owns the temporary workspace.
   Neither registry state nor a queue snapshot can survive these boundaries. *)
open Masc
open Test_patchbay_runtime_fixture

module Batch = Keeper_heartbeat_source_batch
module Turn = Test_patchbay_runtime_turn

type phase = Restore | Consume | Reopen

let argument = "--restart-patchbay-test"
let keeper_name = "reviewer"

type delivery = { event_id : string; task_id : string; verification : string }

let deliveries ~config =
  List.filter_map
    (fun (line : Patchbay_passage.t) ->
      match line.outcome with
      | Patchbay_passage.Delivered _ when String.equal line.cable_id "submitted" ->
          let verification = match Patchbay_signal.verification_id line.envelope with
            | Some id -> id
            | None -> Alcotest.fail "delivery without a committed verification" in
          Some { event_id = line.envelope.event_id; task_id = line.envelope.subject_key; verification }
      | Patchbay_passage.Delivered _ | Patchbay_passage.Already_held _
      | Patchbay_passage.Refused _ | Patchbay_passage.Not_delivered _ -> None)
    (passage_lines ~config)

let effect_title ~verification ~evidence =
  Printf.sprintf "Follow up on %s from %s" verification evidence

(* The fixture worker does a real read followed by a non-idempotent Task write.
   No lookup of an earlier effect can conceal a duplicate intake here. *)
let follow_up ~config ~turn_ref ~observed sent (selection : Keeper_event_queue_state.pending_selection) =
  let open Yojson.Safe.Util in
  let event = match Keeper_event_queue.patchbay_event selection.source with
    | Some event -> event
    | None -> Alcotest.fail "a different wake entered the review turn" in
  let sentence =
    match List.find_opt (fun (row : Keeper_world_observation.pending_board_event) ->
            String.equal row.post_id selection.source.post_id) observed with
    | Some { event_kind = Work_event { sentence; _ }; _ } -> sentence
    | _ -> Alcotest.fail "the selected event did not reach the Keeper's work rows"
  in
  (* Resolve the two inputs to masc_task_history from the Keeper's own
     observation. The passage supplies the candidates and a separate check
     that the identified pair is the one routed for this event. *)
  let names d =
    String_util.contains_substring sentence d.task_id
    && String_util.contains_substring sentence d.verification
  in
  let delivery = match List.filter names sent with
    | [one] -> one
    | [] | _ :: _ :: _ -> Alcotest.fail "the work row does not identify one submission" in
  Alcotest.(check string) "the observed submission belongs to the selected event"
    event.pe_event_id delivery.event_id;
  let { task_id; verification; _ } = delivery in
  let submission = match exact_verification_history ~config ~task_id verification with
    | [verdict; submission] ->
        Alcotest.(check string) "the verdict belongs to this wake" verification
          (verdict |> member "verification_id" |> to_string);
        submission
    | _ -> Alcotest.fail "the selected submission and its verdict are required" in
  Alcotest.(check string) "the submission belongs to this wake" verification
    (submission |> member "verification_id" |> to_string);
  let refs = submission |> member "handoff_context" |> member "evidence_refs" |> to_list in
  let evidence = match refs with
    | [item] -> to_string item
    | _ -> Alcotest.fail "each test submission hands off exactly one source" in
  let read_at = Time_compat.now () in
  let created = create_one ~created_by:keeper_name config (effect_title ~verification ~evidence) in
  let written_at = Time_compat.now () in
  let admitted = match selection.first_admitted_at with
    | Some at -> at | None -> Alcotest.fail "missing durable queue admission" in
  Printf.printf "Wake action %s\n%!"
    (Yojson.Safe.to_string (`Assoc
      ["verification", `String verification; "event", `String delivery.event_id;
       "turn", `String (Ids.Turn_ref.to_string turn_ref); "admitted_at", `Float admitted;
       "history_read_at", `Float read_at; "created_task", `String created;
       "created_at", `Float written_at]))

let consume ~env ~(config : Workspace.config) sent =
  let base_path = config.base_path in
  register_running ~config keeper_name;
  let entry = match Keeper_registry.get ~base_path keeper_name with
    | Some entry -> entry | None -> Alcotest.fail "missing test reviewer" in
  let session_id = Keeper_id.Trace_id.to_string entry.meta.runtime.trace_id in
  let session_dir = Filename.concat base_path "review-session" in
  mkdir_p session_dir;
  let place : Keeper_turn_log_recorder.place =
    { keepers_dir = Workspace.keepers_runtime_dir config; base_path; keeper_name; session_dir; session_id } in
  Eio.Switch.run @@ fun sw ->
  let ctx = Turn.heartbeat_context ~config ~sw ~env in
  let rec next number remaining =
    let intake = Keeper_heartbeat_stimulus_intake.heartbeat_event_intake ~ctx
        ~meta_after_triage:entry.meta in
    Option.iter (fun problem ->
      Alcotest.fail (Keeper_heartbeat_stimulus_intake.event_queue_intake_error_to_string problem))
      intake.event_queue_intake_error;
    let input = Batch.for_turn ~channel:Keeper_world_observation.Scheduled_autonomous intake.source_batch in
    let sources = Batch.sources input in
    let selections = Batch.selections sources in
    let count = List.length selections in
    if count = 0 || count > remaining then Alcotest.fail "unexpected review intake size";
    let turn_ref = Ids.Turn_ref.make ~trace_id:session_id ~absolute_turn:number in
    Keeper_turn_log_turn.around ~place ~turn_ref ~runtime:"test-reviewer" ~task:No_task
      ~stimuli:(List.map Keeper_turn_log_turn.stimulus (Batch.stimuli sources))
      ~succeeded:(fun () -> true) (fun _ ->
        List.iter (follow_up ~config ~turn_ref ~observed:intake.pending_board_events sent) selections);
    List.iter (fun selection -> Turn.acknowledge ~base_path ~keeper_name ~selection) selections;
    if remaining > count then next (number + 1) (remaining - count)
  in
  next 1 (List.length sent)

let check_turns ~config sent =
  let module Log = Keeper_turn_log_finished in
  let path = Log.path ~config ~keeper_name in
  let collect acc (turn : Log.t) =
    Alcotest.(check bool) "the reviewer turn closed successfully" true (turn.outcome = Keeper_turn_log.Completed);
    let ids = List.map (function
      | Keeper_turn_log.Patchbay_event {event} -> event
      | Board _ | Board_routing_pending _ | Board_attention _ | Bootstrap | Tool_result _
      | Schedule _ | Connector _ | Hitl _ | Ask _ | Completion_rejected _ | Completion_approved _
      | Task_cancelled _ | Workspace_message _ | Delegate _ | Fork _ | Check_run _ ->
          Alcotest.fail "non-review stimulus in reviewer log") turn.stimuli in
    Printf.printf "Wake turn %s\n%!"
      (Yojson.Safe.to_string (`Assoc
        ["turn", `String (Ids.Turn_ref.to_string turn.turn_ref); "opened_at", `Float turn.opened_at;
         "closed_at", `Float turn.closed_at; "events", `List (List.map (fun id -> `String id) ids)]));
    Private_jsonl_scan.Continue (ids @ acc)
  in
  let actual, problem = Log.fold ~path ~keeper_name ~init:[] ~f:collect in
  Option.iter (fun detail -> Alcotest.fail detail) problem;
  Alcotest.(check (list string)) "each exact delivery entered a closed turn once"
    (List.map (fun d -> d.event_id) sent) actual

let selection_file base_path = Filename.concat base_path "admitted-wake-sources.json"

(* An automatic ACK can displace the previous one from the live queue.
   The reaction ledger holds every projected receipt. Read it with the
   exact source snapshot and admission revision recorded before the turn. *)
let check_receipts ~(config : Workspace.config) sent =
  let module Outcomes = Keeper_reaction_ledger_source_outcomes in
  let open Yojson.Safe.Util in
  let base_path = config.base_path in
  let state = match Keeper_event_queue_persistence.load_state_result ~base_path ~keeper_name with
    | Ok state -> state | Error detail -> Alcotest.fail detail in
  Alcotest.(check int) "every completion was projected before restart" 0
    (List.length (Keeper_event_queue_state.transition_outbox state));
  let admitted = selection_file base_path |> read_raw |> Yojson.Safe.from_string in
  let selections = match Outcomes.selections_of_yojson admitted with
    | Some selections -> selections
    | None -> Alcotest.fail "malformed or duplicate exact admissions" in
  let observed = Outcomes.observe ~base_path ~keeper_name selections in
  Alcotest.(check string) "cold reader recovered the complete reaction ledger" "read"
    (observed |> member "coverage" |> member "state" |> to_string);
  let sources = observed |> member "sources" |> to_list in
  Alcotest.(check int) "one observation per delivery" (List.length sent) (List.length sources);
  List.iter (fun source ->
    Alcotest.(check (list string)) "one completed turn receipt for this exact source"
      ["ack_turn_completed"]
      (source |> member "receipts" |> to_list
       |> List.map (fun receipt -> receipt |> member "kind" |> to_string))) sources

let strict_backlog config =
  match Workspace_backlog.read_backlog_r config with
  | Ok backlog -> backlog
  | Error detail -> Alcotest.fail detail
let run_phase ~env ~base_path phase =
  let config = Workspace_utils.default_config base_path in
  (match phase with
   | Reopen -> check_receipts ~config (deliveries ~config)
   | Restore | Consume -> ());
  with_installed_runtime ~config (fun () -> Patchbay_kept_sources.recover_sources ~config);
  let backlog = strict_backlog config in
  Alcotest.(check bool) "recovery has no Task submission left to dispatch" true
    (List.for_all (fun (row : Patchbay_task_input.committed) ->
       Option.is_none row.input.submission_verification_id)
       (Patchbay_task_input.pending backlog.patchbay_task_inputs));
  let sent = deliveries ~config in
  if sent = [] then Alcotest.fail "no submissions recovered";
  let pending () =
    match Keeper_event_queue_persistence.pending_selections_result ~base_path ~keeper_name with
    | Ok selections -> selections
    | Error message -> Alcotest.fail message
  in
  let queued = pending () in
  (match phase with
   | Restore | Consume ->
       Alcotest.(check (list (pair string string))) "durable queue contains every immediate delivery"
         (List.map (fun d -> d.event_id, "immediate") sent)
         (List.map (fun (s : Keeper_event_queue_state.pending_selection) ->
            match Keeper_event_queue.patchbay_event s.source with
            | Some e -> e.pe_event_id, Keeper_event_queue.urgency_to_string s.source.urgency
            | None -> Alcotest.fail "unexpected reviewer source") queued)
   | Reopen -> Alcotest.(check int) "no delivery after a durable ACK" 0 (List.length queued));
  match phase with
  | Restore ->
      queued |> Batch.of_selections |> Batch.observed_sources_to_yojson
      |> Yojson.Safe.to_string |> write_raw (selection_file base_path)
  | Consume ->
      consume ~env ~config sent;
      Alcotest.(check int) "completion acknowledged every selected source" 0 (List.length (pending ()))
  | Reopen -> check_turns ~config sent

let child ~base_path stage =
  let phase = match stage with
    | "restore" -> Restore | "consume" -> Consume | "reopen" -> Reopen
    | _ -> invalid_arg "unknown replay stage" in
  let base_path = Unix.realpath base_path in
  if not (String.equal (Filename.dirname base_path) (Unix.realpath (Filename.get_temp_dir_name ()))
          && String.starts_with ~prefix:"test_patchbay_runtime_" (Filename.basename base_path))
  then invalid_arg "expected a temporary Patchbay test workspace";
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Time_compat.set_clock (Eio.Stdenv.clock env);
  Fun.protect ~finally:Time_compat.clear_clock (fun () -> run_phase ~env ~base_path phase)

let restart ~base_path phase =
  let stage = match phase with Restore -> "restore" | Consume -> "consume" | Reopen -> "reopen" in
  let executable = Unix.realpath Sys.executable_name in
  let pid = Unix.create_process executable [|executable; argument; base_path; stage|]
      Unix.stdin Unix.stdout Unix.stderr in
  let rec wait () =
    match Unix.waitpid [] pid with
    | _, status -> status
    | exception Unix.Unix_error (Unix.EINTR, _, _) -> wait () in
  match wait () with
  | Unix.WEXITED 0 -> ()
  | WEXITED code -> Alcotest.failf "Patchbay %s child exited %d" stage code
  | WSIGNALED signal | WSTOPPED signal -> Alcotest.failf "Patchbay %s child signal %d" stage signal
