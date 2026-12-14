(** Trajectory — JSONL-based tool call trajectory logging for Keeper Harness.

    Records every tool call invocation (pre + post) to enable:
    - Deterministic replay of agent behavior
    - Cost accumulation and budget enforcement
    - Entropy detection (repeated tool calls)
    - Behavioral evaluation via eval_harness.ml

    Each keeper session produces a trajectory file at:
      .masc/trajectories/{keeper_name}/{trace_id}.jsonl

    @since 2.73.0 *)

(* ================================================================ *)
(* Types                                                            *)
(* ================================================================ *)

type gate_decision =
  | Pass
  | Reject of string  (** reason *)

type tool_call_entry = {
  ts : float;                       (** Unix timestamp *)
  ts_iso : string;                  (** ISO8601 string *)
  turn : int;                       (** Turn number within session *)
  round : int;                      (** Tool round within turn (1-3) *)
  tool_name : string;
  args_json : string;               (** Raw JSON string of arguments *)
  gate_decision : gate_decision;    (** Pre-execution gate result *)
  result : string option;           (** None if gated/pending, Some output *)
  duration_ms : int;                (** Wall-clock execution time *)
  error : string option;            (** Exception message if failed *)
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

type trajectory = {
  scenario_id : string option;      (** None for live runs, Some for eval *)
  keeper_name : string;
  trace_id : string;
  started_at : float;
  ended_at : float;
  entries : tool_call_entry list;
  total_turns : int;
  total_tool_calls : int;
  outcome : trajectory_outcome;
  task_id : string option;
  (** Claimed task ID for cost attribution.
      Set when keeper claims a task via keeper_task_claim or masc_transition;
      None if no task claimed.
      Enables per-task cost aggregation from trajectory summaries. *)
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
  char_count : int;
}

type trajectory_line =
  | Tool_call of tool_call_entry
  | Withheld_thinking of withheld_thinking_entry

(* ================================================================ *)
(* JSON serialization                                               *)
(* ================================================================ *)

let gate_decision_to_json = function
  | Pass -> `Assoc [("status", `String "pass")]
  | Reject reason -> `Assoc [("status", `String "reject"); ("reason", `String reason)]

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

(** Default truncation limit for result text in JSONL persistence. *)
let default_result_truncation = 500

let entry_to_json ?(result_max_len = default_result_truncation)
    ?runtime_contract ?action_radius (e : tool_call_entry) : Yojson.Safe.t =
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
       ("round", `Int e.round);
       ("tool_name", `String e.tool_name);
       ( "args",
         (try Yojson.Safe.from_string e.args_json with
          | Yojson.Json_error _ -> `String e.args_json) );
       ("gate", gate_decision_to_json e.gate_decision);
       ( "result",
         (match e.result with
          | None -> `Null
          | Some r ->
              if result_max_len > 0 then
                `String
                  (String_util.utf8_safe
                     ~max_bytes:(result_max_len + 3)
                     ~suffix:"..."
                     r
                   |> String_util.to_string)
              else `String r) );
       ("duration_ms", `Int e.duration_ms);
       ("error", Json_util.string_opt_to_json e.error);
     ]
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
    ; "char_count", `Int e.char_count
    ; "redacted", `Bool (e.reasoning_kind = Redacted_thinking)
    ; "content_withheld", `Bool true
    ; "content", `Null
    ]
;;

let trajectory_line_to_json ?(result_max_len = default_result_truncation) = function
  | Tool_call e -> entry_to_json ~result_max_len e
  | Withheld_thinking e -> withheld_thinking_entry_to_json e

let trajectory_to_json (t : trajectory) : Yojson.Safe.t =
  `Assoc [
    ("scenario_id", Json_util.string_opt_to_json t.scenario_id);
    ("keeper_name", `String t.keeper_name);
    ("trace_id", `String t.trace_id);
    ("started_at", `Float t.started_at);
    ("ended_at", `Float t.ended_at);
    ("total_turns", `Int t.total_turns);
    ("total_tool_calls", `Int t.total_tool_calls);
    ("outcome", outcome_to_json t.outcome);
    ("task_id", Json_util.string_opt_to_json t.task_id);
    ("entries", `List (List.map entry_to_json t.entries));
  ]

(* ================================================================ *)
(* JSON deserialization                                             *)
(* ================================================================ *)
(* Decoders live next to the serializers above and are shared by the read
   paths. *)

(* [None] when the row carries no readable gate object: a missing gate is not
   a [Pass], a verdict the row never recorded. Rows that predate the gate
   payload are dropped by the caller instead. *)
let gate_decision_of_json = function
  | `Assoc fields -> (
      match List.assoc_opt "status" fields with
      | Some (`String status) -> (
          match String.lowercase_ascii status with
          | "pass" | "passed" -> Some Pass
          | "reject" | "rejected" | "gated" ->
              let reason =
                match List.assoc_opt "reason" fields with
                | Some (`String value) when String.trim value <> "" -> value
                | _ -> "persisted gate rejection"
              in
              Some (Reject reason)
          | _ -> None)
      | _ -> None)
  | _ -> None

module Tool_sample = struct
  type t = {
    ts : float;
    ts_iso : string;
    tool_name : string;
    duration_ms : int;
    failed : bool;
  }
end

type decoded_tool_call = {
  sample : Tool_sample.t;
  turn : int;
  round : int;
  args : Yojson.Safe.t;
  gate_decision : gate_decision;
  result : string option;
  error : string option;
  execution_id : string option;
}

let tool_call_failed ~gate_decision ~error =
  Option.is_some error
  || (match gate_decision with Reject _ -> true | Pass -> false)

let decode_tool_call ?since (json : Yojson.Safe.t) : decoded_tool_call option =
  try
    match Json_util.assoc_member_opt "type" json with
    | Some (`String "trajectory_summary") -> None
    | Some (`String "thinking") -> None
    | _ ->
        (* Every member [entry_to_json] writes is required with its JSON type,
           as the gate already is. A missing [ts] used to read as [0.0] and a
           missing [tool_name] as [""]: a call the keeper never made, sorted
           before every real one in the dashboard. [result] and [error] are
           written as null when absent, and [execution_id] only when known. *)
        let ( let* ) = Option.bind in
        let member key = Json_util.assoc_member_opt key json in
        let number key =
          match member key with
          | Some (`Float value) -> Some value
          | Some (`Int value) -> Some (Float.of_int value)
          | _ -> None
        in
        let int key = match member key with Some (`Int value) -> Some value | _ -> None in
        let string key =
          match member key with Some (`String value) -> Some value | _ -> None
        in
        let optional_string key =
          match member key with
          | None | Some `Null -> Some None
          | Some (`String value) -> Some (Some value)
          | Some _ -> None
        in
        let* ts = number "ts" in
        let* () =
          match since with
          | Some cutoff when not (ts >= cutoff) -> None
          | None | Some _ -> Some ()
        in
        let* gate_decision =
          gate_decision_of_json (Option.value ~default:`Null (member "gate"))
        in
        let* ts_iso = string "ts_iso" in
        let* turn = int "turn" in
        let* round = int "round" in
        let* tool_name = string "tool_name" in
        let* args = member "args" in
        let* result = optional_string "result" in
        let* duration_ms = int "duration_ms" in
        let* error = optional_string "error" in
        let* execution_id = optional_string "execution_id" in
        let sample : Tool_sample.t =
          { ts; ts_iso; tool_name; duration_ms; failed = tool_call_failed ~gate_decision ~error }
        in
        Some
          {
            sample;
            turn;
            round;
            args;
            gate_decision;
            result;
            error;
            execution_id;
          }
  with
  | Yojson.Json_error _ | Yojson.Safe.Util.Type_error _ -> None

let tool_call_entry_of_json json : tool_call_entry option =
  match decode_tool_call json with
  | None -> None
  | Some { sample; turn; round; args; gate_decision; result; error; execution_id } ->
    Some
      { ts = sample.ts; ts_iso = sample.ts_iso; tool_name = sample.tool_name;
        duration_ms = sample.duration_ms; turn; round;
        args_json = Yojson.Safe.to_string args; gate_decision; result; error; execution_id }

(** Single definition of "this tool call counts as a failure" for dashboard
    aggregation. *)
let entry_is_failure (e : tool_call_entry) : bool =
  tool_call_failed ~gate_decision:e.gate_decision ~error:e.error

let sample_of_entry (e : tool_call_entry) : Tool_sample.t =
  { ts = e.ts; ts_iso = e.ts_iso; tool_name = e.tool_name;
    duration_ms = e.duration_ms; failed = entry_is_failure e }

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

(* ── In-memory round counter ──────────────────────────────────────
   Replaces the read-all-entries-just-to-count-round pattern.
   Key: (keeper_name, trace_id, turn) -> count of tool calls in that turn.
   Hydrated lazily on first access per key. *)

let round_counters : (string * string * int, int) Hashtbl.t = Hashtbl.create 64
let round_high_water : (string * string * int, int) Hashtbl.t = Hashtbl.create 64

(* Guards [round_counters] and [round_high_water] and nothing else. It is never
   held across disk I/O: hydrating a cold key reads the trajectory file, and
   that read suspends the calling fiber (it waits for a domain pool job, or
   stats the file through Eio when no pool is installed). The fibers of one
   domain share one thread, and a [Stdlib.Mutex] raises
   [Sys_error "Mutex.lock: Resource deadlock avoided"] when the thread that
   holds it locks it again. A lock held across the read would therefore make
   the next [next_round] caller of the domain raise instead of wait. *)
let round_counters_mu = Stdlib.Mutex.create ()

(* Initial tail window (in lines) read to hydrate a turn's round count from
   disk. A single turn's tool-call count is far below this bound, so one
   tail read normally captures the whole turn plus the previous-turn boundary.
   Chosen well above realistic per-turn tool-call counts to avoid widening. *)
let default_hydrate_tail_lines = 512

(* Upper bound on the tail window before falling back to a full-file scan.
   Doubling from [default_hydrate_tail_lines] yields 512→1024→2048→4096→8192.
   Beyond this a turn is assumed pathological and a full scan is used so the
   count is never silently truncated. *)
let max_hydrate_tail_lines = 8192

(** Extract the [turn] field from a trajectory JSONL line.  Returns [None] for
    non-entry rows, malformed [turn] fields, and invalid JSON.  Such lines are
    skipped rather than counted or treated as turn-boundaries. *)
let entry_turn_of_line ~(trace_id : string) (line : string) : int option =
  match Yojson.Safe.from_string line with
  | json -> (
      match Json_util.assoc_member_opt "turn" json with
      | Some (`Int n) -> Some n
      | None -> None
      | Some other ->
          Log.Keeper.warn
            "Skipping trajectory line with non-int turn during next_round \
             (trace_id=%s, turn_kind=%s)"
            trace_id (Yojson.Safe.to_string other);
          None)
  | exception Yojson.Json_error msg ->
      Log.Keeper.warn
        "Failed to parse trajectory JSON during next_round (trace_id=%s): %s"
        trace_id msg;
      None
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn ->
      Log.Keeper.warn
        "Unexpected error reading trajectory line (trace_id=%s): %s" trace_id
        (Printexc.to_string exn);
      None

(** Count entries whose [turn = target_turn] within a tail [window] by scanning
    newest→oldest, stopping at the first line strictly older than [target_turn].
    turn is monotonically non-decreasing in append-only file order, so once a
    line with [entry_turn < target_turn] is seen every earlier line is a past
    turn and the scan stops.

    Returns [(count, boundary_found)]. [boundary_found] is true only when a
    strictly-older line was seen, i.e. the window definitely contained the turn
    boundary and [count] is complete. When false, the window may have been
    truncated before the boundary and the caller must widen it or fall back. *)
let count_current_turn_backward ~(trace_id : string) ~(target_turn : int)
    (window : string list) : int * bool =
  (* [window] is oldest-first (load_tail_lines order); reverse to scan the
     newest line first so we can stop as soon as the boundary appears. *)
  let rec scan count = function
    | [] -> (count, false)
    | line :: older -> (
        match entry_turn_of_line ~trace_id line with
        | None -> scan count older (* unparseable: warn+skip, not a boundary *)
        | Some entry_turn ->
            if entry_turn = target_turn then scan (count + 1) older
            else if entry_turn < target_turn then (count, true) (* boundary *)
            else (
              (* entry_turn > target_turn cannot occur under monotonic turn:
                 future turns are appended after, not before, the current turn.
                 Exclude it from the count but keep scanning (do not treat it as
                 a boundary) so an upstream anomaly cannot silently truncate. *)
              Log.Keeper.warn
                "next_round saw future turn %d > %d in trajectory tail \
                 (trace_id=%s); excluding from round count"
                entry_turn target_turn trace_id;
              scan count older))
  in
  scan 0 (List.rev window)

(** Full-file scan fallback: count entries whose [turn = target_turn] across the
    whole trajectory file. Restores the pre-tail-read O(file) cost, used only
    when a turn exceeds [max_hydrate_tail_lines] tool calls. *)
let full_scan_round_count ~(path : string) ~(trace_id : string)
    ~(target_turn : int) : int =
  Fs_compat.load_file path
  |> String.split_on_char '\n'
  |> List.filter (fun line -> String.trim line <> "")
  |> List.fold_left
       (fun acc line ->
         match entry_turn_of_line ~trace_id line with
         | Some n when n = target_turn -> acc + 1
         | _ -> acc)
       0

(** Count existing entries for [turn] by reading a bounded tail of the file
    instead of the whole file. Widens the window (doubling) if the boundary is
    not reached, and only falls back to a full scan past [max_hydrate_tail_lines]
    so the count is exact for every turn size. *)
let hydrate_round_count ~(masc_root : string) ~(keeper_name : string)
    ~(trace_id : string) ~(turn : int) : int =
  let path = trajectory_path masc_root keeper_name trace_id in
  if not (Sys.file_exists path) then 0
  else
    let rec attempt max_lines =
      let window = Dated_jsonl.load_tail_lines path ~max_lines in
      let n = List.length window in
      let count, boundary_found =
        count_current_turn_backward ~trace_id ~target_turn:turn window
      in
      if boundary_found || n < max_lines then
        (* boundary_found: the previous-turn marker was inside the window.
           n < max_lines: load_tail_lines returned fewer lines than requested,
           so the window already spans the whole file — trajectory JSONL is
           append-only with one record per line and no interior blank lines —
           and [count] is complete even without an explicit boundary (e.g. the
           first turn, whose entries reach the top of the file). *)
        count
      else if max_lines >= max_hydrate_tail_lines then (
        (* Window filled to the cap without reaching the boundary. Fall back to
           a full scan rather than risk under-counting a pathologically large
           turn. This restores the pre-optimization cost for that rare case
           only, and never silently truncates. *)
        Log.Keeper.warn
          "next_round tail window exhausted at %d lines without turn boundary \
           (trace_id=%s, turn=%d); falling back to full scan"
          max_lines trace_id turn;
        full_scan_round_count ~path ~trace_id ~target_turn:turn)
      else attempt (max_lines * 2)
    in
    attempt default_hydrate_tail_lines

(** Evict cache entries for turns older than [turn] under the same
    (keeper_name, trace_id). Round counts for a past turn are never queried
    again in the normal monotonic path, so retaining the active hydrated
    counter would grow the table without bound over a long session. Issued
    high-water marks are intentionally retained separately; if a late
    out-of-order caller asks for an older turn, [next_round] must not hand out
    a duplicate round number already returned by this process. Caller must
    hold [round_counters_mu]. *)
let evict_past_turn_keys ~(keeper_name : string) ~(trace_id : string)
    ~(turn : int) : unit =
  let stale =
    Hashtbl.fold
      (fun ((k, t, kt) as key) _ acc ->
        if String.equal k keeper_name && String.equal t trace_id && kt < turn
        then key :: acc
        else acc)
      round_counters []
  in
  List.iter (Hashtbl.remove round_counters) stale

(** Get the next round number for a given (keeper_name, trace_id, turn).
    Lazily hydrates from disk on first access, then increments in-memory.
    This avoids reading the entire JSONL file on every tool call.

    A cold key is hydrated with no lock held. Callers that ask for the same
    cold key at once each read the file; the first to finish installs the
    counter, and the others continue from it and drop what they read. *)
let next_round ~(masc_root : string) ~(keeper_name : string) ~(trace_id : string) ~(turn : int) : int =
  let key = (keeper_name, trace_id, turn) in
  (* Caller must hold [round_counters_mu]. *)
  let issue_after current =
    let next = current + 1 in
    Hashtbl.replace round_counters key next;
    Hashtbl.replace round_high_water key next;
    evict_past_turn_keys ~keeper_name ~trace_id ~turn;
    next
  in
  let from_cache =
    Stdlib.Mutex.protect round_counters_mu (fun () ->
      match Hashtbl.find_opt round_counters key with
      | Some current -> Some (issue_after current)
      | None -> None)
  in
  match from_cache with
  | Some next -> next
  | None ->
    let hydrated =
      hydrate_round_count ~masc_root ~keeper_name ~trace_id ~turn
    in
    Stdlib.Mutex.protect round_counters_mu (fun () ->
      let current =
        match Hashtbl.find_opt round_counters key with
        | Some n ->
          (* Another caller installed the key while this one read the file. The
             installed counter already counts every round that caller issued,
             so what was read here is out of date. *)
          n
        | None ->
          let issued =
            match Hashtbl.find_opt round_high_water key with
            | Some n -> n
            | None -> 0
          in
          max hydrated issued
      in
      issue_after current)

(** Reset round counters for testing. *)
let reset_round_counters_for_testing () =
  Stdlib.Mutex.protect round_counters_mu (fun () ->
    Hashtbl.reset round_counters;
    Hashtbl.reset round_high_water)

let append_withheld_thinking ~(masc_root : string) ~(keeper_name : string)
    ~(trace_id : string) (entry : withheld_thinking_entry) : unit =
  Fun.protect ~finally:(fun () -> Trajectory_write_observation.attempted {masc_root; keeper_name}) (fun () ->
  let dir = trajectories_dir masc_root keeper_name in
  Fs_compat.mkdir_p dir;
  let path = trajectory_path masc_root keeper_name trace_id in
  Fs_compat.append_jsonl path (withheld_thinking_entry_to_json entry))
;;

let summary_to_json (traj : trajectory) =
  `Assoc [
    ("type", `String "trajectory_summary");
    ("keeper_name", `String traj.keeper_name);
    ("trace_id", `String traj.trace_id);
    ("total_turns", `Int traj.total_turns);
    ("total_tool_calls", `Int traj.total_tool_calls);
    ("outcome", outcome_to_json traj.outcome);
    ("task_id", Json_util.string_opt_to_json traj.task_id);
    ("started_at", `Float traj.started_at);
    ("ended_at", `Float traj.ended_at);
  ]
;;

let append_entry ?runtime_contract ?action_radius ~(masc_root : string)
    ~(keeper_name : string) ~(trace_id : string) (entry : tool_call_entry) :
    unit =
  Fun.protect ~finally:(fun () -> Trajectory_write_observation.attempted {masc_root; keeper_name}) (fun () ->
  let dir = trajectories_dir masc_root keeper_name in
  Fs_compat.mkdir_p dir;
  let path = trajectory_path masc_root keeper_name trace_id in
  let json = entry_to_json ?runtime_contract ?action_radius entry in
  Fs_compat.append_jsonl path json)

(* ================================================================ *)
(* Trajectory accumulator (mutable, per-session)                    *)
(* ================================================================ *)

type accumulator_phase =
  | Recording
  | Closing of { trajectory : trajectory; receipt : Trajectory_buffer.receipt }
  | Closed of trajectory

type record_result = Recorded | Recorder_closed

type finalization_result =
  | Finalized of trajectory
  | Finalization_pending of Trajectory_buffer.outcome

type accumulator = {
  mutable entries : tool_call_entry list;
  mutable total_calls : int;
  mutable turn : int;
  keeper_name : string;
  trace_id : string;
  started_at : float;
  masc_root : string;
  mutable task_id : string option;
  (** Claimed task ID for cost attribution, initialized from the execution.
      Propagated to trajectory record on [finalize]. *)
  writer : Trajectory_buffer.t;
  mu : Stdlib.Mutex.t;
  mutable phase : accumulator_phase;
  mutable last_flush : float;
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
  let writer = acquire ~owner:Trajectory_write_observation.{masc_root; keeper_name}
      ~path:(trajectory_path masc_root keeper_name trace_id) in
  let acc = {
    entries = [];
    total_calls = 0;
    turn = 0;
    keeper_name;
    trace_id;
    started_at = Time_compat.now ();
    masc_root;
    task_id;
    writer;
    mu = Stdlib.Mutex.create ();
    phase = Recording;
    last_flush = 0.0;
    on_flush_error;
  } in
  register_accumulator acc;
  acc
;;

let create_accumulator ?on_flush_error ?task_id ~masc_root ~keeper_name ~trace_id () =
  create_accumulator_with_writer ~acquire:Trajectory_buffer.acquire
    ?on_flush_error ?task_id ~masc_root ~keeper_name ~trace_id ()
;;

(** Bind a claimed task to this trajectory for cost attribution. *)
let set_task_id (acc : accumulator) (id : string) : unit =
  Stdlib.Mutex.protect acc.mu (fun () -> acc.task_id <- Some id)

(** Clear task binding (e.g., after masc_transition action=done). *)
let clear_task_id (acc : accumulator) : unit =
  Stdlib.Mutex.protect acc.mu (fun () -> acc.task_id <- None)

let increment_turn (acc : accumulator) : unit =
  Stdlib.Mutex.protect acc.mu (fun () -> acc.turn <- acc.turn + 1)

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
      acc.total_calls <- acc.total_calls + 1;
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
    | Closing {trajectory; receipt} when Trajectory_buffer.is_durable receipt ->
      acc.phase <- Closed trajectory; true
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
    let now = Time_compat.now () in
    Stdlib.Mutex.protect acc.mu (fun () -> acc.last_flush <- now);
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
      let trajectory =
        { scenario_id=None; keeper_name=acc.keeper_name; trace_id=acc.trace_id
        ; started_at=acc.started_at; ended_at=Time_compat.now (); entries=List.rev acc.entries
        ; total_turns=acc.turn; total_tool_calls=acc.total_calls; outcome; task_id=acc.task_id }
      in
      let receipt = Trajectory_buffer.enqueue acc.writer (summary_to_json trajectory) in
      acc.phase <- Closing {trajectory; receipt});
  let flushed = flush_pending acc in
  Stdlib.Mutex.protect acc.mu (fun () ->
    match acc.phase with
    | Closed trajectory -> Finalized trajectory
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

(** Count tool calls in current turn. *)
let calls_in_current_turn (acc : accumulator) : int =
  Stdlib.Mutex.protect acc.mu (fun () ->
    List_util.count_if (fun (e : tool_call_entry) -> e.turn = acc.turn) acc.entries)

(* ================================================================ *)
(* Tool stats aggregation                                          *)
(* ================================================================ *)

type tool_stat = {
  name : string;
  call_count : int;
  success_count : int;
  failure_count : int;
  avg_duration_ms : int;
  p95_duration_ms : int;
  max_duration_ms : int;
  last_used_at : string;
}

type hourly_bucket = {
  hour : string;
  call_count : int;
  error_count : int;
}

(** Compute p95 from a sorted int array. *)
let p95_of_sorted (durations : int array) : int =
  let n = Array.length durations in
  if n = 0 then 0
  else
    let idx = min (n - 1) (int_of_float (Float.round (float_of_int n *. 0.95))) in
    durations.(idx)

module String_map = Map.Make (String)

let aggregate_samples (samples : Tool_sample.t list) : tool_stat list =
  let by_tool =
    List.fold_left
      (fun acc (e : Tool_sample.t) ->
        match String_map.find_opt e.tool_name acc with
        | None ->
          let succ = if e.failed then 0 else 1 in
          let fail = if e.failed then 1 else 0 in
          String_map.add e.tool_name ([e.duration_ms], succ, fail, e.ts, e.ts_iso) acc
        | Some (durations, succ, fail, max_ts, max_iso) ->
          let succ' = if e.failed then succ else succ + 1 in
          let fail' = if e.failed then fail + 1 else fail in
          let (ts', iso') = if e.ts > max_ts then (e.ts, e.ts_iso) else (max_ts, max_iso) in
          String_map.add e.tool_name (e.duration_ms :: durations, succ', fail', ts', iso') acc)
      String_map.empty
      samples
  in
  let stats =
    String_map.fold
      (fun name (durations, succ, fail, _max_ts, last_iso) acc ->
        let count = succ + fail in
        let total_dur = List.fold_left (+) 0 durations in
        let avg = if count > 0 then total_dur / count else 0 in
        let sorted = Array.of_list durations in
        Array.sort Int.compare sorted;
        let max_d = if Array.length sorted > 0 then sorted.(Array.length sorted - 1) else 0 in
        { name;
          call_count = count;
          success_count = succ;
          failure_count = fail;
          avg_duration_ms = avg;
          p95_duration_ms = p95_of_sorted sorted;
          max_duration_ms = max_d;
          last_used_at = last_iso;
        } :: acc)
      by_tool
      []
  in
  List.sort (fun (a : tool_stat) (b : tool_stat) -> Int.compare b.call_count a.call_count) stats

let aggregate_tool_stats entries = aggregate_samples (List.map sample_of_entry entries)

(** Truncate a Unix timestamp to the start of its UTC hour. *)
let hour_start_iso (ts : float) : string =
  let t = Unix.gmtime ts in
  Printf.sprintf "%04d-%02d-%02dT%02d:00:00Z"
    (t.tm_year + 1900) (t.tm_mon + 1) t.tm_mday t.tm_hour

let timeline_of_samples (samples : Tool_sample.t list) : hourly_bucket list =
  let by_hour =
    List.fold_left
      (fun acc (e : Tool_sample.t) ->
        let hour = hour_start_iso e.ts in
        let error = if e.failed then 1 else 0 in
        match String_map.find_opt hour acc with
        | None -> String_map.add hour (1, error) acc
        | Some (c, errs) ->
          String_map.add hour (c + 1, errs + error) acc)
      String_map.empty
      samples
  in
  String_map.bindings by_hour
  |> List.map (fun (hour, (call_count, error_count)) -> { hour; call_count; error_count })

let hourly_timeline entries = timeline_of_samples (List.map sample_of_entry entries)

let tool_stat_to_json (s : tool_stat) : Yojson.Safe.t =
  `Assoc [
    ("name", `String s.name);
    ("call_count", `Int s.call_count);
    ("success_count", `Int s.success_count);
    ("failure_count", `Int s.failure_count);
    ("avg_duration_ms", `Int s.avg_duration_ms);
    ("p95_duration_ms", `Int s.p95_duration_ms);
    ("max_duration_ms", `Int s.max_duration_ms);
    ("last_used_at", `String s.last_used_at);
  ]

let hourly_bucket_to_json (b : hourly_bucket) : Yojson.Safe.t =
  `Assoc [
    ("hour", `String b.hour);
    ("call_count", `Int b.call_count);
    ("error_count", `Int b.error_count);
  ]

let trace_files dir =
  if Sys.file_exists dir then
    Sys.readdir dir |> Array.to_list
    |> List.filter_map (fun name ->
         if Filename.check_suffix name ".jsonl" then Some (Filename.concat dir name)
         else None)
  else []

let fold_trace_contents path ~init ~f contents =
  contents |> String.split_on_char '\n'
  |> List.fold_left (fun acc line ->
       match Dated_jsonl.entry_of_physical_line ~path line with
       | Some (Parsed json) -> f acc json
       | None | Some (Malformed_json _) -> acc) init

let read_entries_since ~masc_root ~keeper_name ~since =
  trace_files (trajectories_dir masc_root keeper_name)
  |> List.fold_left (fun entries path ->
       match Fs_compat.load_file path with
       | exception Sys_error _ -> entries
       | contents ->
         fold_trace_contents path ~init:entries contents ~f:(fun entries json ->
           match tool_call_entry_of_json json with
           | Some entry when entry.ts >= since -> entry :: entries
           | Some _ | None -> entries)) []
  |> List.sort (fun (a : tool_call_entry) (b : tool_call_entry) -> compare a.ts b.ts)

type tool_activity = {
  tools : tool_stat list;
  timeline : hourly_bucket list;
  latest_ts : float option;
}

type activity_file_stamp = {
  af_dev : int;
  af_ino : int;
  af_size : int;
  af_perm : int;
  af_uid : int;
  af_gid : int;
  af_mtime : float;
  af_ctime : float;
}

let activity_settle_window_s = 0.05
let activity_prune_drift_s = 3600.0
let tool_activity_cache_max_keepers = 256
let keeper_summary_cache_max = 4

let lstat_regular_activity_file path =
  match Unix.lstat path with
  | { Unix.st_kind = Unix.S_REG
    ; st_dev; st_ino; st_size; st_perm; st_uid; st_gid; st_mtime; st_ctime; _ } ->
    Some { af_dev = st_dev; af_ino = st_ino; af_size = st_size
         ; af_perm = st_perm; af_uid = st_uid; af_gid = st_gid
         ; af_mtime = st_mtime; af_ctime = st_ctime }
  | { Unix.st_kind =
        Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK
    ; _ } -> None
  | exception Unix.Unix_error _ -> None

let activity_file_stamp_equal (a : activity_file_stamp) (b : activity_file_stamp) =
  a.af_dev = b.af_dev
  && a.af_ino = b.af_ino
  && a.af_size = b.af_size
  && a.af_perm = b.af_perm
  && a.af_uid = b.af_uid
  && a.af_gid = b.af_gid
  && Float.equal a.af_mtime b.af_mtime
  && Float.equal a.af_ctime b.af_ctime

let activity_stat_settled ~now (st : activity_file_stamp) =
  now -. st.af_mtime >= activity_settle_window_s
  && now -. st.af_ctime >= activity_settle_window_s

type retained_activity = {
  cursor : Dated_jsonl.append_cursor;
  retained_since : float;
  samples : Tool_sample.t list;
  tail_samples : Tool_sample.t list;
  settled_stat : activity_file_stamp option;
}

type cached_activity_summary = {
  cas_files : retained_activity String_map.t;
  cas_retained_since : float;
  cas_excluded_max_ts : float;
  cas_included_min_ts : float;
  cas_activity : tool_activity;
}

type keeper_activity_cache = {
  files : retained_activity String_map.t Atomic.t;
  summaries : cached_activity_summary list Atomic.t;
  mutable last_read_at : float;
}

let tool_activity_cache : (string, keeper_activity_cache) Hashtbl.t = Hashtbl.create 16

let tool_activity_cache_mutex = Mutex.create ()

let tool_activity_cache_for ~retain_since dir =
  let now = Time_compat.now () in
  Mutex.protect tool_activity_cache_mutex (fun () ->
    Hashtbl.filter_map_inplace (fun _ cache ->
      if cache.last_read_at < retain_since then None else Some cache) tool_activity_cache;
    match Hashtbl.find_opt tool_activity_cache dir with
    | Some cache -> cache.last_read_at <- now; cache
    | None ->
      while Hashtbl.length tool_activity_cache >= tool_activity_cache_max_keepers do
        let victim =
          Hashtbl.fold
            (fun k v best ->
               match best with
               | None -> Some (k, v.last_read_at)
               | Some (_, oldest) ->
                 if v.last_read_at < oldest then Some (k, v.last_read_at) else best)
            tool_activity_cache None
        in
        match victim with
        | None -> ()
        | Some (k, _) -> Hashtbl.remove tool_activity_cache k
      done;
      let entry =
        { files = Atomic.make String_map.empty
        ; summaries = Atomic.make []
        ; last_read_at = now
        }
      in
      Hashtbl.add tool_activity_cache dir entry;
      entry)

let samples_since since = List.filter (fun (s : Tool_sample.t) -> s.ts >= since)

let read_activity_fallback path ~f =
  try
    Fs_compat.Input.with_open
      ~path
      ~open_input:(In_channel.open_gen [Open_rdonly; Open_binary; Open_nonblock] 0)
      (fun channel ->
        let stats = Unix.fstat (Unix.descr_of_in_channel channel) in
        if stats.Unix.st_kind <> Unix.S_REG then []
        else fold_trace_contents path ~init:[] ~f (really_input_string channel stats.st_size))
  with Sys_error _ | End_of_file | Unix.Unix_error _ -> []

let combine_tail_and_samples ~tail_samples ~samples =
  match tail_samples with
  | [] -> samples
  | tail -> tail @ samples

let rec read_activity_file ~now_wall ~retain_since path previous =
  let fast_hit =
    match previous with
    | Some file when Float.compare file.retained_since retain_since <= 0 ->
      (match file.settled_stat, lstat_regular_activity_file path with
       | Some expected, Some observed
         when activity_file_stamp_equal expected observed
              && activity_stat_settled ~now:now_wall observed ->
         if retain_since -. file.retained_since <= activity_prune_drift_s then
           Some
             ( combine_tail_and_samples ~tail_samples:file.tail_samples ~samples:file.samples
             , Some file
             , true )
         else
           let samples = samples_since retain_since file.samples in
           let tail_samples = samples_since retain_since file.tail_samples in
           let pruned = { file with retained_since = retain_since; samples; tail_samples } in
           Some (combine_tail_and_samples ~tail_samples ~samples, Some pruned, false)
       | Some _, Some _ | Some _, None | None, Some _ | None, None -> None)
    | Some _ | None -> None
  in
  match fast_hit with
  | Some hit -> hit
  | None ->
    let cursor, samples =
      match previous with
      | Some file when file.retained_since <= retain_since ->
        Some file.cursor, samples_since retain_since file.samples
      | Some _ | None -> None, []
    in
    let add samples json =
      match decode_tool_call ~since:retain_since json with
      | Some call -> call.sample :: samples
      | None -> samples
    in
    let fold samples = function
      | Dated_jsonl.Parsed json -> add samples json
      | Dated_jsonl.Malformed_json _ -> samples
    in
    let stat_before = lstat_regular_activity_file path in
    match Dated_jsonl.fold_private_file_appended_entries_result path ~cursor ~init:samples ~f:fold with
    | Ok (Dated_jsonl.Appended ((samples, tail), cursor)) ->
      let now_after = Unix.gettimeofday () in
      let stat_after = lstat_regular_activity_file path in
      let settled_stat =
        match stat_before, stat_after with
        | Some s1, Some s2
          when activity_file_stamp_equal s1 s2
               && activity_stat_settled ~now:now_wall s1
               && activity_stat_settled ~now:now_after s2 -> Some s2
        | Some _, Some _ | Some _, None | None, Some _ | None, None -> None
      in
      let tail_samples = Option.fold ~none:[] ~some:(fold []) tail in
      let retained = { cursor; retained_since = retain_since; samples; tail_samples; settled_stat } in
      combine_tail_and_samples ~tail_samples ~samples, Some retained, false
    | Ok Dated_jsonl.Cursor_invalidated when Option.is_some cursor ->
      read_activity_file ~now_wall ~retain_since path None
    | Ok Dated_jsonl.Cursor_invalidated | Error _ ->
      (* A file may have moved between inspection and opening. Answer using
         the ordinary read, while only a verified read can advance the cursor. *)
      read_activity_fallback path ~f:add, previous, false

let rec take_summaries n = function
  | [] -> []
  | _ when n <= 0 -> []
  | x :: rest -> x :: take_summaries (n - 1) rest

let lookup_activity_summary summaries ~files ~since =
  if not (Float.is_finite since) then None
  else
    List.find_map
      (fun (entry : cached_activity_summary) ->
        if entry.cas_files == files
           && Float.compare since entry.cas_retained_since >= 0
           && Float.compare since entry.cas_excluded_max_ts > 0
           && Float.compare since entry.cas_included_min_ts <= 0
        then Some entry.cas_activity
        else None)
      summaries

let record_activity_summary cache ~files ~retained_since ~excluded_max_ts ~included_min_ts activity =
  let entry =
    { cas_files = files
    ; cas_retained_since = retained_since
    ; cas_excluded_max_ts = excluded_max_ts
    ; cas_included_min_ts = included_min_ts
    ; cas_activity = activity
    }
  in
  let rec update () =
    let current = Atomic.get cache.summaries in
    let same_files = List.filter (fun (e : cached_activity_summary) -> e.cas_files == files) current in
    let next = entry :: take_summaries (keeper_summary_cache_max - 1) same_files in
    if not (Atomic.compare_and_set cache.summaries current next) then update ()
  in
  update ()

let read_tool_activity ~masc_root ~keeper_name ~since ~retain_since =
  let retain_since = min since retain_since in
  let dir = trajectories_dir masc_root keeper_name in
  match trace_files dir with
  | [] ->
    Mutex.protect tool_activity_cache_mutex (fun () -> Hashtbl.remove tool_activity_cache dir);
    { tools = []; timeline = []; latest_ts = None }
  | paths ->
    let cache = tool_activity_cache_for ~retain_since dir in
    let previous = Atomic.get cache.files in
    let now_wall = Unix.gettimeofday () in
    let files, samples_lists, all_reused, path_count =
      List.fold_left (fun (files, rows, reused, count) path ->
        let samples, retained, file_reused =
          read_activity_file ~now_wall ~retain_since path (String_map.find_opt path previous)
        in
        let files =
          match retained with
          | Some file -> String_map.add path file files
          | None -> files
        in
        files, samples :: rows, (reused && file_reused), count + 1)
        (String_map.empty, [], true, 0) paths
    in
    let files =
      if all_reused && path_count = String_map.cardinal previous then previous
      else (
        (* A concurrent refresh may have started from the same cursor. Use its
           publication if it wins, without delaying this request or overwriting it. *)
        ignore (Atomic.compare_and_set cache.files previous files);
        files)
    in
    let files_stable =
      files == Atomic.get cache.files
      && path_count = String_map.cardinal files
    in
    let cached =
      if files_stable
      then lookup_activity_summary (Atomic.get cache.summaries) ~files ~since
      else None
    in
    match cached with
    | Some activity -> activity
    | None ->
      (* The projections only use per-tool and per-hour order. Keep physical
         traversal order for tied timestamps, as the detailed reader's stable
         timestamp sort would. *)
      let all_samples = List.concat samples_lists in
      let included_rev = ref [] in
      let excluded_max_ts = ref Float.neg_infinity in
      let included_min_ts = ref Float.infinity in
      let latest_ts = ref None in
      let all_finite = ref (Float.is_finite since && Float.is_finite retain_since) in
      List.iter (fun (s : Tool_sample.t) ->
        if not (Float.is_finite s.ts) then all_finite := false;
        if s.ts >= since then (
          included_rev := s :: !included_rev;
          if Float.compare s.ts !included_min_ts < 0 then included_min_ts := s.ts;
          match !latest_ts with
          | Some ts when ts >= s.ts -> ()
          | Some _ | None -> latest_ts := Some s.ts)
        else if Float.compare s.ts !excluded_max_ts > 0 then
          excluded_max_ts := s.ts) all_samples;
      let samples = List.rev !included_rev in
      let activity =
        { tools = aggregate_samples samples
        ; timeline = timeline_of_samples samples
        ; latest_ts = !latest_ts
        }
      in
      if files_stable && !all_finite then (
        let max_retained_since =
          String_map.fold
            (fun _ (file : retained_activity) acc -> Float.max acc file.retained_since)
            files retain_since
        in
        record_activity_summary cache ~files ~retained_since:max_retained_since
          ~excluded_max_ts:!excluded_max_ts ~included_min_ts:!included_min_ts activity);
      activity

(* ================================================================ *)
(* Read trajectory from JSONL (for replay/eval)                     *)
(* ================================================================ *)

let read_entries ~(masc_root : string) ~(keeper_name : string) ~(trace_id : string)
    : tool_call_entry list =
  let path = trajectory_path masc_root keeper_name trace_id in
  if not (Sys.file_exists path) then []
  else
    let content = Fs_compat.load_file path in
    String.split_on_char '\n' content
    |> List.filter (fun line -> String.trim line <> "")
    |> List.filter_map (fun line ->
        try
          let json = Yojson.Safe.from_string line in
          tool_call_entry_of_json json
        with Yojson.Json_error _ | Yojson.Safe.Util.Type_error _ -> None)

type trajectory_line_decode_result =
  | Parsed_line of trajectory_line
  | Skipped_line
  | Malformed_line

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
    , Json_util.assoc_member_opt "char_count" json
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
    , Some (`Int char_count)
    , Some (`Bool redacted)
    , (None | Some (`Bool true))
    , Some `Null ) when turn >= 0 && char_count >= 0 ->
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
      | "redacted_thinking" when redacted && char_count = 0 ->
        Some Redacted_thinking
      | _ -> None
    in
    (match block_index, reasoning_kind with
     | Some block_index, Some reasoning_kind ->
       Some { ts; ts_iso; turn; block_index; reasoning_kind; char_count }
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
  | _ ->
      (match tool_call_entry_of_json json with
       | Some entry -> Parsed_line (Tool_call entry)
       | None -> Malformed_line)
;;

(* Rows that fail to parse or decode here are silently dropped from the
   dashboard's /trajectory response with no signal at all -- unlike the
   internal_history merge path (see
   [Server_dashboard_http_keeper_api_trace.log_internal_history_skips]),
   which already tracks skipped/total and logs a per-read summary. Follow
   the same summarized-WARN pattern rather than warn-per-row: a busy trace
   file re-read on every dashboard read would otherwise flood the log the
   same way the internal_history path did before that fix. *)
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
  List.rev lines_rev, skipped, total
;;

(** Read all trajectory lines including thinking entries. *)
let read_all_lines ~(masc_root : string) ~(keeper_name : string) ~(trace_id : string)
    : trajectory_line list =
  let path = trajectory_path masc_root keeper_name trace_id in
  if not (Sys.file_exists path) then []
  else
    let content = Fs_compat.load_file path in
    String.split_on_char '\n' content
    |> List.filter (fun line -> String.trim line <> "")
    |> trajectory_lines_of_jsonl_lines ~trace_id
    |> fun (lines, _skipped, _total) -> lines

type cached_recent_lines =
  { rl_dev : int
  ; rl_ino : int
  ; rl_size : int
  ; rl_perm : int
  ; rl_uid : int
  ; rl_gid : int
  ; rl_mtime : float
  ; rl_ctime : float
  ; rl_lines : trajectory_line list
  ; rl_skipped : int
  ; rl_total : int
  ; mutable rl_last_used : int
  }

let recent_lines_cache_mu = Stdlib.Mutex.create ()
let recent_lines_cache : (string * int, cached_recent_lines) Hashtbl.t = Hashtbl.create 64
let recent_lines_cache_max = 128
let recent_lines_cache_clock = ref 0
let recent_lines_settle_window_sec = 0.05

let recent_stat_is_settled ~now (st : Unix.stats) =
  now -. st.Unix.st_mtime >= recent_lines_settle_window_sec
  && now -. st.Unix.st_ctime >= recent_lines_settle_window_sec

let recent_stats_equal (a : Unix.stats) (b : Unix.stats) =
  a.Unix.st_dev = b.Unix.st_dev
  && a.Unix.st_ino = b.Unix.st_ino
  && a.Unix.st_size = b.Unix.st_size
  && a.Unix.st_perm = b.Unix.st_perm
  && a.Unix.st_uid = b.Unix.st_uid
  && a.Unix.st_gid = b.Unix.st_gid
  && Float.equal a.Unix.st_mtime b.Unix.st_mtime
  && Float.equal a.Unix.st_ctime b.Unix.st_ctime

let recent_stat_matches_cached (st : Unix.stats) (c : cached_recent_lines) =
  c.rl_dev = st.Unix.st_dev
  && c.rl_ino = st.Unix.st_ino
  && c.rl_size = st.Unix.st_size
  && c.rl_perm = st.Unix.st_perm
  && c.rl_uid = st.Unix.st_uid
  && c.rl_gid = st.Unix.st_gid
  && Float.equal c.rl_mtime st.Unix.st_mtime
  && Float.equal c.rl_ctime st.Unix.st_ctime

let recent_lines_cache_remove key =
  Stdlib.Mutex.protect recent_lines_cache_mu (fun () ->
    Hashtbl.remove recent_lines_cache key)

let recent_lines_cache_store key (st : Unix.stats) ~lines ~skipped ~total =
  Stdlib.Mutex.protect recent_lines_cache_mu (fun () ->
    incr recent_lines_cache_clock;
    let entry =
      { rl_dev = st.Unix.st_dev
      ; rl_ino = st.Unix.st_ino
      ; rl_size = st.Unix.st_size
      ; rl_perm = st.Unix.st_perm
      ; rl_uid = st.Unix.st_uid
      ; rl_gid = st.Unix.st_gid
      ; rl_mtime = st.Unix.st_mtime
      ; rl_ctime = st.Unix.st_ctime
      ; rl_lines = lines
      ; rl_skipped = skipped
      ; rl_total = total
      ; rl_last_used = !recent_lines_cache_clock
      }
    in
    Hashtbl.replace recent_lines_cache key entry;
    while Hashtbl.length recent_lines_cache > recent_lines_cache_max do
      let victim =
        Hashtbl.fold
          (fun k v best ->
             match best with
             | None -> Some (k, v)
             | Some (_, bv) ->
               if v.rl_last_used < bv.rl_last_used then Some (k, v) else best)
          recent_lines_cache
          None
      in
      match victim with
      | None -> ()
      | Some (k, _) -> Hashtbl.remove recent_lines_cache k
    done)

let read_recent_lines
      ~(masc_root : string)
      ~(keeper_name : string)
      ~(trace_id : string)
      ~(max_lines : int)
  : trajectory_line list
  =
  let path = trajectory_path masc_root keeper_name trace_id in
  let key = (path, max_lines) in
  let now_before = Unix.gettimeofday () in
  let read_uncached () =
    Dated_jsonl.load_tail_lines path ~max_lines
    |> trajectory_lines_of_jsonl_lines ~trace_id
  in
  match Unix.stat path with
  | exception Unix.Unix_error _ ->
    recent_lines_cache_remove key;
    let lines, _skipped, _total = read_uncached () in
    lines
  | st ->
    if st.Unix.st_kind <> Unix.S_REG then begin
      recent_lines_cache_remove key;
      let lines, _skipped, _total = read_uncached () in
      lines
    end else
      let settled_before = recent_stat_is_settled ~now:now_before st in
      let hit =
        if not settled_before then None
        else
          Stdlib.Mutex.protect recent_lines_cache_mu (fun () ->
            match Hashtbl.find_opt recent_lines_cache key with
            | Some cached when recent_stat_matches_cached st cached ->
              incr recent_lines_cache_clock;
              cached.rl_last_used <- !recent_lines_cache_clock;
              Some (cached.rl_lines, cached.rl_skipped, cached.rl_total)
            | Some _ | None -> None)
      in
      match hit with
      | Some (lines, skipped, total) ->
        log_trajectory_line_skips ~trace_id ~skipped ~total;
        lines
      | None ->
        let lines, skipped, total = read_uncached () in
        if settled_before then begin
          match Unix.stat path with
          | after
            when after.Unix.st_kind = Unix.S_REG
                 && recent_stats_equal st after
                 && recent_stat_is_settled ~now:(Unix.gettimeofday ()) after ->
            recent_lines_cache_store key after ~lines ~skipped ~total
          | _ | (exception Unix.Unix_error _) -> recent_lines_cache_remove key
        end else
          recent_lines_cache_remove key;
        lines
