(** A record of each tool call a Keeper makes, one JSONL file for each trace:
    [.masc/trajectories/{keeper_name}/{trace_id}.jsonl]. *)

(* ================================================================ *)
(* Types                                                            *)
(* ================================================================ *)

type tool_call_entry = {
  ts : float;                       (** Unix timestamp *)
  ts_iso : string;                  (** ISO8601 string *)
  turn : int;                       (** Turn number within session *)
  tool_name : string;
  args : Yojson.Safe.t;
  result : string option;
  duration_ms : int;                (** Wall-clock execution time *)
  error : string option;            (** Exception message if failed *)
  disposition : Tool_measurement.disposition option;
  execution_id : string option;
      (** Canonical join key minted at the dispatch boundary; the
          tool_calls JSONL row for the same execution carries the identical
          value. Plain string here: Trajectory is a dependency-leaf
          persistence record, the typed [Ids.Execution_id.t] lives at the
          mint site. *)
}

type trajectory_outcome =
  | Completed
  | Failed of string
  | Timeout
  | Gated of string  (** rejected by pre-execution gate *)

type summary = {
  keeper_name : string;
  trace_id : string;
  started_at : float;
  ended_at : float;
  total_turns : int;
  total_tool_calls : int;
  outcome : trajectory_outcome;
  task_id : string option;
  (** The Task the Keeper held when the record was opened. *)
}

(* ================================================================ *)
(* Thinking entries                                                  *)
(* ================================================================ *)

type withheld_reasoning_kind =
  | Thinking_block
  | Reasoning_details
  | Redacted_thinking

type withheld_thinking_entry = {
  ts : float;
  ts_iso : string;
  turn : int;
  block_index : int;
  reasoning_kind : withheld_reasoning_kind;
  byte_count : int;
  codepoint_count : int option;
}

type trajectory_line =
  | Tool_call of tool_call_entry
  | Withheld_thinking of withheld_thinking_entry

(* ================================================================ *)
(* JSON serialization                                               *)
(* ================================================================ *)

let outcome_to_json = function
  | Completed -> `String "completed"
  | Failed msg -> `Assoc [("status", `String "failed"); ("reason", `String msg)]
  | Timeout -> `String "timeout"
  | Gated reason -> `Assoc [("status", `String "gated"); ("reason", `String reason)]

let outcome_to_string = function
  | Completed -> "completed"
  | Failed msg -> Printf.sprintf "failed: %s" msg
  | Timeout -> "timeout"
  | Gated reason -> Printf.sprintf "gated: %s" reason

(* Bytes of a call's result that its row keeps. *)
let max_result_bytes = 500

let entry_to_json ?runtime_contract ?action_radius (e : tool_call_entry) : Yojson.Safe.t =
  let runtime_contract_field =
    match runtime_contract with
    | Some value -> [ ("runtime_contract", value) ]
    | None -> []
  in
  let action_radius_field =
    match action_radius with
    | Some value -> [ ("action_radius", value) ]
    | None -> []
  in
  `Assoc
    ([
       ("ts", `Float e.ts);
       ("ts_iso", `String e.ts_iso);
       ("turn", `Int e.turn);
       ("tool_name", `String e.tool_name);
       ("args", e.args);
       ( "result",
         Json_encode.string_opt
           (Option.map
              (fun result ->
                String_util.utf8_safe ~max_bytes:(max_result_bytes + 3) ~suffix:"..." result
                |> String_util.to_string)
              e.result) );
       ("duration_ms", `Int e.duration_ms);
       ("error", Json_encode.string_opt e.error);
     ]
    @ (match e.disposition with
       | Some value -> [ "disposition", Tool_measurement.disposition_to_yojson value ]
       | None -> [])
    @ (match e.execution_id with
       | Some id -> [ ("execution_id", `String id) ]
       | None -> [])
    @ runtime_contract_field @ action_radius_field)

let withheld_reasoning_kind_to_string = function
  | Thinking_block -> "thinking"
  | Reasoning_details -> "reasoning_details"
  | Redacted_thinking -> "redacted_thinking"
;;

let withheld_thinking_entry_to_json (e : withheld_thinking_entry) : Yojson.Safe.t =
  `Assoc
    [ "type", `String "thinking"
    ; "ts", `Float e.ts
    ; "ts_iso", `String e.ts_iso
    ; "turn", `Int e.turn
    ; ( "identity"
      , `Assoc
          [ "source", `String "trajectory_block"
          ; "block_index", `Int e.block_index
          ] )
    ; "observation", `String "withheld"
    ; "reasoning_kind", `String (withheld_reasoning_kind_to_string e.reasoning_kind)
    ; "present", `Bool true
    ; "byte_count", `Int e.byte_count
    ; "codepoint_count", Option.fold ~none:`Null ~some:(fun n -> `Int n) e.codepoint_count
    ; "redacted", `Bool (e.reasoning_kind = Redacted_thinking)
    ; "content_withheld", `Bool true
    ; "content", `Null
    ]
;;

(* ================================================================ *)
(* JSON deserialization                                             *)
(* ================================================================ *)
(* Decoders live next to the serializers above and are shared by the read
   paths. *)

let observed_disposition (entry : tool_call_entry) =
  match entry.disposition, entry.error with
  | Some outcome, _ -> Some outcome
  | None, Some _ -> Some Tool_measurement.Failed
  | None, None -> None
;;

(* Every member [entry_to_json] writes is required with its JSON type. A missing
   [ts] read as [0.0], or a missing [tool_name] as [""], would be a call the
   Keeper never made, before every real one. [result] and [error] are written as
   null when absent, and [execution_id] only when known. *)
let tool_call_entry_of_json (json : Yojson.Safe.t) : tool_call_entry option =
  let open Option.Syntax in
  let member key = Json_util.assoc_member_opt key json in
  let int key = match member key with Some (`Int value) -> Some value | _ -> None in
  let string key = match member key with Some (`String value) -> Some value | _ -> None in
  let optional_string key =
    match member key with
    | None | Some `Null -> Some None
    | Some (`String value) -> Some (Some value)
    | Some _ -> None
  in
  let* ts =
    match member "ts" with
    | Some (`Float value) -> Some value
    | Some (`Int value) -> Some (Float.of_int value)
    | _ -> None
  in
  let* ts_iso = string "ts_iso" in
  let* turn = int "turn" in
  let* tool_name = string "tool_name" in
  let* args = member "args" in
  let* result = optional_string "result" in
  let* duration_ms = int "duration_ms" in
  let* error = optional_string "error" in
  let* execution_id = optional_string "execution_id" in
  let* disposition =
    match member "disposition" with
    | None -> Some None
    | Some value ->
      Result.to_option (Tool_measurement.disposition_of_yojson value) |> Option.map Option.some
  in
  let valid_timestamp =
    Float.is_finite ts &&
    (match Unix.gmtime ts with
     | _ -> true
     | exception Unix.Unix_error _ -> false)
  in
  if not valid_timestamp || String.trim tool_name = "" || String.trim ts_iso = ""
     || turn < 0 || duration_ms < 0 || Option.exists (fun id -> String.trim id = "") execution_id
  then None
  else Some { ts; ts_iso; turn; tool_name; args; result; duration_ms; error; execution_id; disposition }

(* ================================================================ *)
(* File I/O                                                         *)
(* ================================================================ *)

let trajectories_dir (masc_root : string) (keeper_name : string) : string =
  Filename.concat
    (Filename.concat masc_root (Common.keeper_runtime_store_dirname Common.Keeper_trajectories))
    keeper_name

let trajectory_path (masc_root : string) (keeper_name : string) (trace_id : string) : string =
  Filename.concat (trajectories_dir masc_root keeper_name)
    (Printf.sprintf "%s.jsonl" trace_id)

(* [Fs_compat.append_jsonl] serializes appends to one path across domains
   through its own per-path mutex registry, so the calls below delegate to
   it directly. *)

let append_withheld_thinking ~(masc_root : string) ~(keeper_name : string)
    ~(trace_id : string) (entry : withheld_thinking_entry) : unit =
  let dir = trajectories_dir masc_root keeper_name in
  Fs_compat.mkdir_p dir;
  let path = trajectory_path masc_root keeper_name trace_id in
  Fs_compat.append_jsonl path (withheld_thinking_entry_to_json entry)
;;

let summary_to_json (traj : summary) =
  `Assoc [
    ("type", `String "trajectory_summary");
    ("keeper_name", `String traj.keeper_name);
    ("trace_id", `String traj.trace_id);
    ("total_turns", `Int traj.total_turns);
    ("total_tool_calls", `Int traj.total_tool_calls);
    ("outcome", outcome_to_json traj.outcome);
    ("task_id", Json_encode.string_opt traj.task_id);
    ("started_at", `Float traj.started_at);
    ("ended_at", `Float traj.ended_at);
  ]
;;

let append_entry ?runtime_contract ?action_radius ~(masc_root : string)
    ~(keeper_name : string) ~(trace_id : string) (entry : tool_call_entry) :
    unit =
  let dir = trajectories_dir masc_root keeper_name in
  Fs_compat.mkdir_p dir;
  let path = trajectory_path masc_root keeper_name trace_id in
  let json = entry_to_json ?runtime_contract ?action_radius entry in
  Fs_compat.append_jsonl path json

(* ================================================================ *)
(* Trajectory accumulator (mutable, per-session)                    *)
(* ================================================================ *)

type accumulator_phase =
  | Recording
  | Closing of { summary : summary; receipt : Trajectory_buffer.receipt }
  | Closed of summary

type record_result = Recorded | Recorder_closed

type finalization_result =
  | Finalized of summary
  | Finalization_pending of Trajectory_buffer.outcome

type accumulator = {
  mutable entries : tool_call_entry list;
  mutable turn : int;
  keeper_name : string;
  trace_id : string;
  started_at : float;
  masc_root : string;
  task_id : string option;
  writer : Trajectory_buffer.t;
  mu : Stdlib.Mutex.t;
  mutable phase : accumulator_phase;
  mutable on_flush_error : (exn -> unit) option;
}

(* Global registry of active accumulators for batch flush.
   The background flush fiber iterates this to drain pending queues. *)
let active_accumulators : accumulator list ref = ref []
let active_acc_mu = Stdlib.Mutex.create ()

let register_accumulator (acc : accumulator) =
  Stdlib.Mutex.protect active_acc_mu (fun () ->
    active_accumulators := acc :: !active_accumulators)

let unregister_accumulator (acc : accumulator) =
  Stdlib.Mutex.protect active_acc_mu (fun () ->
    active_accumulators := List.filter (fun current -> current != acc) !active_accumulators)

let create_accumulator_with_writer ~acquire ?on_flush_error ?task_id ~masc_root ~keeper_name ~trace_id () : accumulator =
  let writer = acquire ~path:(trajectory_path masc_root keeper_name trace_id) in
  let acc = {
    entries = [];
    turn = 0;
    keeper_name;
    trace_id;
    started_at = Time_compat.now ();
    masc_root;
    task_id;
    writer;
    mu = Stdlib.Mutex.create ();
    phase = Recording;
    on_flush_error;
  } in
  register_accumulator acc;
  acc
;;

let create_accumulator ?on_flush_error ?task_id ~masc_root ~keeper_name ~trace_id () =
  create_accumulator_with_writer ~acquire:Trajectory_buffer.acquire
    ?on_flush_error ?task_id ~masc_root ~keeper_name ~trace_id ()
;;

let set_turn (acc : accumulator) (turn : int) : unit =
  Stdlib.Mutex.protect acc.mu (fun () -> if turn > acc.turn then acc.turn <- turn)

let record_entry ?runtime_contract ?action_radius ?on_persist_error
    (acc : accumulator) (entry : tool_call_entry) : record_result =
  let json = entry_to_json ?runtime_contract ?action_radius entry in
  Stdlib.Mutex.protect acc.mu (fun () ->
    match acc.phase with
    | Closing _ | Closed _ -> Recorder_closed
    | Recording ->
      acc.entries <- entry :: acc.entries;
      (match on_persist_error, acc.on_flush_error with
       | Some cb, None -> acc.on_flush_error <- Some cb
       | Some _, Some _ | None, (None | Some _) -> ());
      ignore (Trajectory_buffer.enqueue acc.writer json : Trajectory_buffer.receipt);
      Recorded)
;;

exception Persistence_issue of Trajectory_persistence.issue

let retire_if_finalized acc =
  let retire = Stdlib.Mutex.protect acc.mu (fun () ->
    match acc.phase with
    | Closing {summary; receipt} when Trajectory_buffer.is_durable receipt ->
      acc.phase <- Closed summary; true
    | Recording | Closing _ | Closed _ -> false)
  in
  if retire then begin
    unregister_accumulator acc;
    Trajectory_buffer.release acc.writer
  end
;;

let observe_flush acc outcome =
  retire_if_finalized acc;
  match outcome with
  | Trajectory_buffer.Flushed {rows=_; cleanup_failure} ->
    Option.iter (fun failure -> Log.Keeper.warn
      "Trajectory append committed with descriptor settlement failure for %s: %s"
      acc.trace_id (Fs_compat.private_jsonl_operation_failure_to_string failure)) cleanup_failure
  | Trajectory_buffer.Retryable_failure issue
  | Trajectory_buffer.Indeterminate_failure issue ->
    Log.Keeper.error "Trajectory persistence incomplete for %s: %s"
      acc.trace_id (Trajectory_persistence.issue_to_string issue);
    let callback = Stdlib.Mutex.protect acc.mu (fun () -> acc.on_flush_error) in
    (match callback with
     | None -> ()
     | Some report ->
       (try report (Persistence_issue issue) with
        | Eio.Cancel.Cancelled _ as cancellation -> raise cancellation
        | exception_ -> Log.Keeper.warn "Failed to report trajectory persistence issue for %s: %s"
            acc.trace_id (Printexc.to_string exception_)))
  | Trajectory_buffer.Empty | Trajectory_buffer.Busy | Trajectory_buffer.Blocked _ -> ()
;;

let flush_pending acc =
  let outcome = Trajectory_buffer.flush acc.writer in
  let owners = Stdlib.Mutex.protect active_acc_mu (fun () ->
    List.filter (fun owner -> owner.writer == acc.writer) !active_accumulators) in
  List.iter (fun owner -> observe_flush owner outcome) owners;
  outcome
;;

(** Flush pending entries for all active accumulators.
    Called by the background flush fiber in server_runtime_bootstrap. *)
let flush_all_pending () : unit =
  let outcomes = Trajectory_buffer.flush_all () in
  let accs = Stdlib.Mutex.protect active_acc_mu (fun () -> !active_accumulators) in
  List.iter (fun acc ->
    match List.find_opt (fun (writer, _) -> writer == acc.writer) outcomes with
    | Some (_, outcome) -> observe_flush acc outcome
    | None -> ()) accs
;;

let finalize acc outcome =
  Stdlib.Mutex.protect acc.mu (fun () ->
    match acc.phase with
    | Closing _ | Closed _ -> ()
    | Recording ->
      let summary =
        { keeper_name=acc.keeper_name; trace_id=acc.trace_id
        ; started_at=acc.started_at; ended_at=Time_compat.now ()
        ; total_turns=acc.turn; total_tool_calls=List.length acc.entries
        ; outcome; task_id=acc.task_id }
      in
      let receipt = Trajectory_buffer.enqueue acc.writer (summary_to_json summary) in
      acc.phase <- Closing {summary; receipt});
  let flushed = flush_pending acc in
  Stdlib.Mutex.protect acc.mu (fun () ->
    match acc.phase with
    | Closed summary -> Finalized summary
    | Recording | Closing _ -> Finalization_pending flushed)
;;

module For_testing = struct
  let create_accumulator_with_append ~append ?on_flush_error ~masc_root ~keeper_name ~trace_id () =
    create_accumulator_with_writer
      ~acquire:(Trajectory_buffer.For_testing.acquire_with_append ~append)
      ?on_flush_error ~masc_root ~keeper_name ~trace_id ()

  let pending_depth acc = Trajectory_buffer.depth acc.writer
  let finalized acc = Stdlib.Mutex.protect acc.mu (fun () ->
    match acc.phase with Closed _ -> true | Recording | Closing _ -> false)
end

(* ================================================================ *)
(* Reading a trace                                                  *)
(* ================================================================ *)

type trajectory_line_decode_result =
  | Parsed_line of trajectory_line
  | Skipped_line
  | Malformed_line

(* The old writer applied String.length. There is no text from which to
   recover its scalar count. Mixing old and new units is ambiguous. *)
let withheld_counts = function
  | `Assoc fields ->
    let values name =
      List.filter_map (fun (k, v) -> if String.equal name k then Some v else None) fields
    in
    (match values "char_count", values "byte_count", values "codepoint_count" with
     | [`Int bytes], [], [] | [], [`Int bytes], [`Null] when bytes >= 0 -> Some (bytes, None)
     | [], [`Int bytes], [`Int points]
       when bytes >= 0 && points <= bytes && points >= bytes / 4 + Bool.to_int (bytes mod 4 <> 0) ->
       Some (bytes, Some points)
     | _ -> None)
  | _ -> None
;;

let withheld_thinking_entry_of_json json =
  let ts =
    match Json_util.assoc_member_opt "ts" json with
    | Some (`Float ts) -> Some ts
    | Some (`Int ts) -> Some (Float.of_int ts)
    | _ -> None
  in
  match
    ( ts
    , Json_util.assoc_member_opt "ts_iso" json
    , Json_util.assoc_member_opt "turn" json
    , Json_util.assoc_member_opt "identity" json
    , Json_util.assoc_member_opt "reasoning_kind" json
    , Json_util.assoc_member_opt "present" json
    , withheld_counts json
    , Json_util.assoc_member_opt "redacted" json
    , Json_util.assoc_member_opt "content_withheld" json
    , Json_util.assoc_member_opt "content" json )
  with
  | ( Some ts
    , Some (`String ts_iso)
    , Some (`Int turn)
    , Some (`Assoc identity)
    , Some (`String reasoning_kind)
    , Some (`Bool true)
    , Some (byte_count, codepoint_count)
    , Some (`Bool redacted)
    , (None | Some (`Bool true))
    , Some `Null ) when turn >= 0 ->
    let block_index =
      match List.assoc_opt "source" identity, List.assoc_opt "block_index" identity with
      | Some (`String "trajectory_block"), Some (`Int block_index)
        when block_index >= 0 ->
        Some block_index
      | _ -> None
    in
    let reasoning_kind =
      match reasoning_kind with
      | "thinking" when not redacted -> Some Thinking_block
      | "reasoning_details" when not redacted -> Some Reasoning_details
      | "redacted_thinking" when redacted && byte_count = 0 && codepoint_count = None ->
        Some Redacted_thinking
      | _ -> None
    in
    (match block_index, reasoning_kind with
     | Some block_index, Some reasoning_kind ->
       Some { ts; ts_iso; turn; block_index; reasoning_kind; byte_count; codepoint_count }
     | _ -> None)
  | _ -> None
;;

let trajectory_line_of_json json =
  match Json_util.assoc_member_opt "type" json with
  | Some (`String "trajectory_summary") -> Skipped_line
  | Some (`String "thinking") ->
      (match Json_util.assoc_member_opt "observation" json with
       | Some (`String "withheld") ->
         (match withheld_thinking_entry_of_json json with
          | Some entry -> Parsed_line (Withheld_thinking entry)
          | None -> Malformed_line)
       | _ -> Malformed_line)
  | None | Some (`String "tool_call") ->
      (match tool_call_entry_of_json json with
       | Some entry -> Parsed_line (Tool_call entry)
       | None -> Malformed_line)
  | Some _ -> Malformed_line
;;

(* One line for each read of the file, not one for each row: a trace is read
   again whenever it grew. *)
let log_trajectory_line_skips ~trace_id ~skipped ~total =
  if skipped > 0 then
    Log.Keeper.warn
      "trajectory trace %s: %d of %d rows did not decode to a trajectory \
       line (malformed JSON or unrecognized shape)"
      trace_id skipped total
;;

let trajectory_lines_of_jsonl_lines ~trace_id lines =
  let lines_rev, skipped, total =
    List.fold_left
      (fun (acc, skipped, total) line ->
         let decode =
           try Yojson.Safe.from_string line |> trajectory_line_of_json with
           | Yojson.Json_error _ | Yojson.Safe.Util.Type_error _ -> Malformed_line
         in
         match decode with
         | Parsed_line parsed -> parsed :: acc, skipped, total + 1
         | Skipped_line -> acc, skipped, total + 1
         | Malformed_line -> acc, skipped + 1, total + 1)
      ([], 0, 0)
      lines
  in
  log_trajectory_line_skips ~trace_id ~skipped ~total;
  List.rev lines_rev
;;

(* The rows of one trace a reader is given, counted from its end. *)
let recent_rows_max = 500

let recent_lines : trajectory_line list File_version_cache.Strict.t =
  File_version_cache.Strict.create ~max_entries:128 ()

type never = |

let read_recent_lines ~masc_root ~keeper_name ~trace_id =
  let path = trajectory_path masc_root keeper_name trace_id in
  match
    File_version_cache.Strict.load_regular recent_lines path ~decode:(fun () ->
      Ok
        (Dated_jsonl.load_tail_lines path ~max_lines:recent_rows_max
         |> trajectory_lines_of_jsonl_lines ~trace_id))
  with
  | Ok lines -> lines
  | Error (_ : never) -> .
