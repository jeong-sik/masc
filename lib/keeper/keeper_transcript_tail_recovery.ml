module Store = Keeper_checkpoint_store
module History = Keeper_checkpoint_store.Saved_history
module Unit_ = Keeper_transcript_unit
module Link = Keeper_native_result_link
module Projection = Agent_core.Agent.Execution_projection
module Invocation = Agent_core.Tool_contract.Invocation
module Types = Agent_core.Types

type turn =
  | Turn_ended
  | Turn_left_open
  | Operation_unread of string

type keeper_outcome =
  | Nothing_to_close
  | Closed of { tool_use_ids : string list; result_errors : string list; turn : turn }
  | Unparseable of Unit_.structural_error
  | Meta_unavailable of string
  | Checkpoint_unavailable of History.ref_error
  | Commit_rejected of Store.checkpoint_cas_error

type report =
  { examined : int
  ; closed : int
  ; tool_results_appended : int
  ; unparseable : int
  ; failed : int
  ; outcomes : (string * keeper_outcome) list
  }

let empty_report =
  { examined = 0
  ; closed = 0
  ; tool_results_appended = 0
  ; unparseable = 0
  ; failed = 0
  ; outcomes = []
  }
;;

(* A history this build reads, or the outcome of a keeper that has none. *)
let history_or_outcome = function
  | Error History.Ref_not_found ->
    (* No canonical checkpoint: the keeper has not saved one on this trace
       (an official-client lane, or a trace whose checkpoint a purge moved
       aside), so there is no open tool cycle to close. Reporting it as a
       load failure logged an ERROR and counted one recovery failure on
       every boot -- 27 boots on 2026-09-22 for one such keeper. *)
    Error Nothing_to_close
  | Ok (History.Superseded _) ->
    (* The next turn starts fresh and does not replay this history, so no
       tool cycle in it is open for that turn. *)
    Error Nothing_to_close
  | Error
      ((History.Ref_read_failed _ | History.Ref_identity_invalid _
       | History.Ref_session_mismatch _ | History.Ref_lock_failed _) as error) ->
    Error (Checkpoint_unavailable error)
  | Ok (History.Read history) -> Ok history
;;

(* How the canonical's history ends, read from its last message back to the
   last one that requests tool calls. Reading every keeper's whole history
   took a boot 15 to 214 seconds, in 25 boots from 2026-11-08 to 2026-11-10
   (#46541), so a history is read whole only when this says a request awaits
   results.

   The store asks for the messages one by one, last message first, and each
   once, so [reading] always holds what the messages after the one asked
   leave. *)
let tail_end ~session_dir ~session_id =
  let reading = ref Unit_.tail_reading_start in
  Store.find_last_agent_core_message ~session_dir ~session_id (fun message ->
    match Unit_.read_tail_message !reading message with
    | Unit_.Tail_end ending -> Some ending
    | Unit_.Reads_message_before earlier ->
      reading := earlier;
      None)
  |> Result.map (function
    | Some ending -> ending
    | None ->
      (* No message requests a tool call. *)
      Unit_.Every_request_answered)
;;

(* A root journal can span many rounds with the same provider tool-use
   ID. Even within this round, check the physical position and input. *)
let read_round ~base_path ~keeper_name (link : Link.t) =
  let open Result.Syntax in
  let module Journal = Keeper_request_execution in
  let* journal = Journal.reopen ~base_path ~keeper_name ~call_id:link.call_id in
  let* projection = Journal.projection journal in
  let+ results = Projection.settled_tool_invocations projection
    |> Result.map_error Projection.error_to_string in
  List.filter (fun (result : Projection.settled_tool_invocation) ->
    Invocation.turn result.invocation = link.turn) results
;;

let requests = function
  | [] -> []
  | (assistant : Types.message) :: _ ->
    List.filter_map
      (function
        | Types.ToolUse { id; name; input } -> Some (id, name, input)
        | Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolReference _
        | ToolResult _ | Image _ | Document _ | Audio _ -> None)
      assistant.content
    |> List.mapi (fun index (id, name, input) -> id, (index, name, input))
;;

let result_for ~media_store ~calls ~settled id =
  match List.assoc_opt id calls with
  | None -> Error "no request for the missing result"
  | Some (index, name, input) ->
    match List.filter (fun (result : Projection.settled_tool_invocation) ->
      Invocation.planned_index result.invocation = index) settled with
    | [] -> Ok (Unit_.interrupted_closer id)
    | [result] when String.equal (Invocation.tool_use_id result.invocation) id
                    && String.equal result.tool_name name && Yojson.Safe.equal result.input input ->
      (* The projection validates the result ID against the invocation.
         Convert any wire media to the same stored references as a live run. *)
      Agent_core.History.of_wire_block media_store result.result
      |> Result.map (fun block -> Types.make_message ~role:Types.Tool [block])
      |> Result.map_error (fun error -> Agent_core.Error.to_string (Agent_core.Error.Media error))
    | _ :: _ -> Error "the settled invocation does not uniquely match the request"
;;

let answers ~base_path ~keeper_name checkpoint suffix ids =
  let unknown errors = List.map Unit_.interrupted_closer ids, errors in
  match Link.read checkpoint with
  | Ok None -> unknown []
  | Error detail -> unknown [detail]
  | Ok (Some link) ->
    match read_round ~base_path ~keeper_name link with
    | Error detail -> unknown [detail]
    | Ok settled ->
      let media_store = Tool_blob_media_store.of_base_path ~base_path in
      let calls = requests suffix in
      List.fold_right
        (fun id (messages, errors) ->
           match result_for ~media_store ~calls ~settled id with
           | Ok message -> message :: messages, errors
           | Error detail -> Unit_.interrupted_closer id :: messages, detail :: errors)
        ids ([], [])
;;

type closure =
  { candidate : Agent_core.Checkpoint.t
  ; tool_use_ids : string list
  ; result_errors : string list
  }

(* Read a journal only after validating the whole history and only when
   its last round needs answers. No execution or continuation is opened. *)
let close_request ~base_path ~keeper_name checkpoint =
  let open Result.Syntax in
  let+ { Unit_.protected_suffix; _ } =
    Unit_.partition checkpoint.Agent_core.Checkpoint.messages
  in
  match protected_suffix with
  | [] -> None
  | _ :: _ ->
    let tool_use_ids = Unit_.unresolved_tool_use_ids protected_suffix in
    let results, result_errors =
      answers ~base_path ~keeper_name checkpoint protected_suffix tool_use_ids
    in
    let candidate = { (Link.clear checkpoint) with messages = checkpoint.messages @ results } in
    Some { candidate; tool_use_ids; result_errors }
;;

(* The closers end the interrupted turn, so its messages become one
   bundle and the next turn starts with no open message. A chat operation goes
   on from its checkpoint: its messages stay open, the closers with them, as
   its own end would have left them. *)
let boundary = function
  | Turn_ended -> Agent_core.Checkpoint_objects.Turn_closes
  | Turn_left_open | Operation_unread _ -> Agent_core.Checkpoint_objects.Turn_continues
;;

let install ?keeper_name ~session_dir ~expected_source_ref ~turn candidate =
  Store.save_agent_core_if_source ?keeper_name ~session_dir ~expected_source_ref
    ~boundary:(boundary turn) candidate
;;

let close_tail_of_whole_history ~operation_was_cut_off ~base_path ~keeper_name ~session_dir
      ~session_id
  =
  match
    history_or_outcome
      (Store.saved_history_of_ref (Store.load_agent_core_with_ref ~session_dir ~session_id))
  with
  | Error outcome -> outcome
  | Ok (checkpoint, expected_source_ref) ->
    (match close_request ~base_path ~keeper_name checkpoint with
     | Error structural -> Unparseable structural
     | Ok None -> Nothing_to_close
     | Ok (Some { candidate; tool_use_ids; result_errors }) ->
       let turn =
         match operation_was_cut_off keeper_name with
         | Ok false -> Turn_ended
         | Ok true -> Turn_left_open
         | Error detail -> Operation_unread detail
       in
       (match install ~session_dir ~expected_source_ref ~turn candidate with
        | Store.Installed _ -> Closed { tool_use_ids; result_errors; turn }
        | Store.Not_installed { cause; _ } -> Commit_rejected cause))
;;

(* A keeper with no durable metadata, or whose canonical checkpoint has not been
   written yet, has no in-flight tool cycle to recover. Those are ordinary
   startup states, not failures, so they do not inflate the failure count that
   [observe_preparation_stage] reports. *)
let recover_keeper ~operation_was_cut_off config name =
  match Keeper_meta_store.read_meta config name with
  | Error error -> Meta_unavailable error
  | Ok None -> Nothing_to_close
  | Ok (Some meta) ->
    let session_id = Keeper_id.Trace_id.to_string meta.runtime.trace_id in
    let session_dir =
      Filename.concat (Keeper_types_support.session_base_dir_ config) session_id
    in
    (match
       history_or_outcome (Store.saved_history_of_ref (tail_end ~session_dir ~session_id))
     with
     | Error outcome -> outcome
     | Ok Unit_.Every_request_answered -> Nothing_to_close
     | Ok Unit_.Request_awaits_results ->
       close_tail_of_whole_history ~operation_was_cut_off ~base_path:config.base_path
         ~keeper_name:name ~session_dir ~session_id)
;;

let accumulate report (name, outcome) =
  let report = { report with examined = report.examined + 1 } in
  let report =
    match outcome with
    | Nothing_to_close -> report
    | Closed { tool_use_ids; result_errors; turn } ->
      { report with
        closed = report.closed + 1
      ; failed =
          (match result_errors, turn with
           | [], (Turn_ended | Turn_left_open) -> report.failed
           | _ :: _, _ | [], Operation_unread _ -> report.failed + 1)
      ; tool_results_appended =
          report.tool_results_appended + List.length tool_use_ids
      }
    | Unparseable _ -> { report with unparseable = report.unparseable + 1 }
    | Meta_unavailable _ | Checkpoint_unavailable _ | Commit_rejected _ ->
      { report with failed = report.failed + 1 }
  in
  { report with outcomes = (name, outcome) :: report.outcomes }
;;

let log_outcome name outcome =
  match outcome with
  | Nothing_to_close -> ()
  | Closed { tool_use_ids; result_errors; turn } ->
    List.iter
      (fun detail -> Log.Keeper.error
        "transcript_tail_recovery: keeper=%s could not confirm native result: %s" name detail)
      result_errors;
    (match turn with
     | Turn_ended | Turn_left_open -> ()
     | Operation_unread detail ->
       Log.Keeper.error
         "transcript_tail_recovery: keeper=%s left the turn open; whether it ran a chat operation \
          is not known: %s"
         name detail);
    (* This is the line that says a lane was saved from
       latching, so it is not silent even on the happy path. *)
    Log.Keeper.warn
      "transcript_tail_recovery: closed interrupted tool cycle keeper=%s \
       tool_use_ids=%s"
      name
      (String.concat "," tool_use_ids)
  | Unparseable structural ->
    Log.Keeper.error
      "transcript_tail_recovery: keeper=%s history does not parse; the \
       reset-required latch stands: %s"
      name
      (Unit_.show_structural_error structural)
  | Meta_unavailable detail ->
    Log.Keeper.error
      "transcript_tail_recovery: keeper=%s durable metadata unavailable: %s"
      name
      detail
  | Checkpoint_unavailable error ->
    (* The cause decides the remedy: a lock failure is transient, damaged
       bytes are not. *)
    Log.Keeper.error
      "transcript_tail_recovery: keeper=%s canonical checkpoint unavailable: %s"
      name
      (Store.saved_history_ref_error_to_string error)
  | Commit_rejected _ ->
    Log.Keeper.error
      "transcript_tail_recovery: keeper=%s closed tail was not installed"
      name
;;

(* A turn can stop without a process restart. Finish a linked request before
   hydration or an approval can put a new message after it. The next writer
   may read the canonical head again, so a repaired prompt alone would lose
   the settlement. A tail's own read proof binds the save to the whole head. *)
let recover_before_turn ~base_path ~keeper_name ~session_dir ~trace_id history =
  let module Turn = Keeper_turn_history in
  let open Result.Syntax in
  let checkpoint = Turn.checkpoint history in
  match Link.read checkpoint with
  | Ok None -> Ok history
  | Ok (Some _) | Error _ ->
    let unread detail = Store.Store_error ("native result recovery: " ^ detail) in
    let* messages =
      Turn.whole (Turn.front ~session_dir history) checkpoint.messages
      |> Result.map_error (fun error -> unread (Store.before_base_error_to_string error))
    in
    let* closure =
      close_request ~base_path ~keeper_name { checkpoint with messages }
      |> Result.map_error (fun error -> Store.Parse_error (Unit_.show_structural_error error))
    in
    match closure with
    | None -> Ok history
    | Some { candidate; tool_use_ids; result_errors } ->
      let* snapshot =
        Turn.exact_snapshot ~expected_session_id:trace_id history
        |> Result.map_error (fun error -> unread (Turn.snapshot_error_to_string error))
      in
      (* Nothing goes on with this turn: while the process lives, a chat
         operation is not handed on with a call unsettled (RFC
         restart-resumes-running-chat-operations 4.5). *)
      let turn = Turn_ended in
      let installed =
        install ~keeper_name ~session_dir
          ~expected_source_ref:(Turn.snapshot_reference snapshot) ~turn candidate
      in
      match Store.require_confirmed_installation installed with
      | Ok _ ->
        log_outcome keeper_name (Closed { tool_use_ids; result_errors; turn });
        Ok (Turn.Full candidate)
      | Error (Store.Not_installed { cause; _ }) ->
        Error (unread (Store.checkpoint_cas_error_to_string cause))
      | Error (Store.Installed { auxiliary; _ }) ->
        let reasons = List.map Store.checkpoint_installation_auxiliary_to_string auxiliary in
        Error (unread (String.concat ", " reasons))
;;

let recover_open_tails ~operation_was_cut_off config =
  let names = Keeper_meta_store.persisted_keeper_names config in
  let report =
    List.fold_left
      (fun report name ->
         Startup_progress.beat ();
         let outcome = recover_keeper ~operation_was_cut_off config name in
         log_outcome name outcome;
         accumulate report (name, outcome))
      empty_report
      names
  in
  { report with outcomes = List.rev report.outcomes }
;;
