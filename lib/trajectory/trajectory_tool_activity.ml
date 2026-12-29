(* See trajectory_tool_activity.mli. *)

module String_map = Map.Make (String)

type tool_stat = {
  name : string;
  call_count : int;
  success_count : int;
  failure_count : int;
  deferred_count : int;
  unknown_count : int;
  avg_duration_ms : int;
  p95_duration_ms : int;
  max_duration_ms : int;
  last_used_at : string;
}

type hourly_bucket = {
  hour : string;
  call_count : int;
  error_count : int;
  deferred_count : int;
  unknown_count : int;
}

type read_issue = {
  file : string;
  invalid_json : int;
  invalid_record : int;
  first_skipped_record : int option;
  last_skipped_record : int option;
  unreadable : bool;
}

type t = {
  tools : tool_stat list;
  timeline : hourly_bucket list;
  latest_ts : float option;
  issues : read_issue list;
  conflicting_executions : int;
  partial_read : bool;
}

let read_issue_to_json (issue : read_issue) =
  `Assoc [ "file", `String issue.file; "invalid_json", `Int issue.invalid_json
         ; "invalid_record", `Int issue.invalid_record; "unreadable", `Bool issue.unreadable
         ; "first_skipped_record", Json_encode.int_opt issue.first_skipped_record
         ; "last_skipped_record", Json_encode.int_opt issue.last_skipped_record ]

let tool_stat_to_json (s : tool_stat) : Yojson.Safe.t =
  `Assoc [
    ("name", `String s.name);
    ("call_count", `Int s.call_count);
    ("success_count", `Int s.success_count);
    ("failure_count", `Int s.failure_count);
    ("deferred_count", `Int s.deferred_count);
    ("unknown_count", `Int s.unknown_count);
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
    ("deferred_count", `Int b.deferred_count);
    ("unknown_count", `Int b.unknown_count);
  ]

(* What the counts need of a call. Its arguments and result are not kept. *)
type call = {
  ts : float;
  ts_iso : string;
  tool_name : string;
  duration_ms : int;
  disposition : Tool_measurement.disposition option;
  execution_id : string option;
}

let call_of_entry (entry : Trajectory.tool_call_entry) =
  { ts = entry.ts
  ; ts_iso = entry.ts_iso
  ; tool_name = entry.tool_name
  ; duration_ms = entry.duration_ms
  ; disposition = Trajectory.observed_disposition entry
  ; execution_id = entry.execution_id
  }

(* IDs come from dispatch and are shared by a deferred receipt and its
   settlement. Never join on a tool name, timestamp or arguments. Conflicting
   terminal receipts leave one unresolved call and an explicit gap. *)
type resolution = Consistent of call | Conflict of call

let reconcile previous call =
  let later a b = if a.ts > b.ts then a else b in
  match previous with
  | Conflict prior -> Conflict (later prior call)
  | Consistent prior when not (String.equal prior.tool_name call.tool_name) ->
    Conflict (later prior call)
  | Consistent prior ->
    let open Tool_measurement in
    match prior.disposition, call.disposition with
    | Some Completed, Some Failed | Some Failed, Some Completed -> Conflict (later prior call)
    | None, None | Some Deferred, Some Deferred
    | Some Completed, Some Completed | Some Failed, Some Failed -> Consistent (later prior call)
    | Some _, None | Some (Completed | Failed), Some Deferred -> previous
    | None, Some _ | Some Deferred, Some (Completed | Failed) -> Consistent call
;;

let coalesce ~since calls =
  let add (known, separate) call =
    match call.execution_id with
    | None -> known, call :: separate
    | Some id ->
      let update = function
        | None -> Some (Consistent call)
        | Some prior -> Some (reconcile prior call)
      in
      String_map.update id update known, separate
  in
  let known, separate = List.fold_left add (String_map.empty, []) calls in
  String_map.fold (fun _ identity (calls, conflicts) ->
    match identity with
    | Consistent call -> call :: calls, conflicts
    | Conflict call ->
      { call with disposition = None } :: calls,
      (if call.ts >= since then conflicts + 1 else conflicts))
    known (separate, 0)
;;

type counts = { successes : int; failures : int; deferred : int; unknown : int }

let zero = { successes = 0; failures = 0; deferred = 0; unknown = 0 }

let count counts call =
  match call.disposition with
  | Some Tool_measurement.Completed -> { counts with successes = counts.successes + 1 }
  | Some Failed -> { counts with failures = counts.failures + 1 }
  | Some Deferred -> { counts with deferred = counts.deferred + 1 }
  | None -> { counts with unknown = counts.unknown + 1 }
;;

type tally = {
  durations : int list;
  counts : counts;
  newest : call;
}

let tools_of_calls calls =
  let add tallies call =
    let update previous =
      let tally = match previous with
        | None -> { durations = []; counts = zero; newest = call }
        | Some tally -> tally
      in
      Some
        { durations = call.duration_ms :: tally.durations
        ; counts = count tally.counts call
        ; newest = (if call.ts > tally.newest.ts then call else tally.newest) }
    in
    String_map.update call.tool_name update tallies
  in
  let stat name tally =
    let durations = Array.of_list tally.durations in
    Array.sort Int.compare durations;
    let call_count = Array.length durations in
    { name
    ; call_count
    ; success_count = tally.counts.successes
    ; failure_count = tally.counts.failures
    ; deferred_count = tally.counts.deferred
    ; unknown_count = tally.counts.unknown
    ; avg_duration_ms = Array.fold_left ( + ) 0 durations / call_count
    ; p95_duration_ms =
        Option.fold ~none:0 ~some:(Array.get durations) (Tool_rank_laws.rank P95 call_count)
    ; max_duration_ms = durations.(call_count - 1)
    ; last_used_at = tally.newest.ts_iso
    }
  in
  List.fold_left add String_map.empty calls
  |> String_map.mapi stat
  |> String_map.bindings
  |> List.map snd
  |> List.stable_sort (fun (a : tool_stat) (b : tool_stat) ->
    Int.compare b.call_count a.call_count)

let hour_start_iso ts =
  let t = Unix.gmtime ts in
  Printf.sprintf "%04d-%02d-%02dT%02d:00:00Z"
    (t.tm_year + 1900) (t.tm_mon + 1) t.tm_mday t.tm_hour

let timeline_of_calls calls =
  let add buckets call =
    let hour = hour_start_iso call.ts in
    String_map.update hour
      (fun prior -> Some (count (Option.value ~default:zero prior) call)) buckets
  in
  List.fold_left add String_map.empty calls
  |> String_map.bindings
  |> List.map (fun (hour, counts) ->
       { hour; call_count = counts.successes + counts.failures + counts.deferred + counts.unknown
       ; error_count = counts.failures; deferred_count = counts.deferred
       ; unknown_count = counts.unknown })

type contents = { calls : call list; records : int; issue : read_issue }

let empty_contents path =
  { calls = []; records = 0
  ; issue = { file = Filename.basename path; invalid_json = 0; invalid_record = 0
            ; first_skipped_record = None; last_skipped_record = None; unreadable = false } }
;;

let damage contents kind =
  let issue = contents.issue in
  let first_skipped_record =
    match issue.first_skipped_record with
    | None -> Some contents.records
    | Some _ as earlier -> earlier
  in
  let issue = { issue with first_skipped_record; last_skipped_record = Some contents.records } in
  let issue = match kind with
    | `Json -> { issue with invalid_json = issue.invalid_json + 1 }
    | `Record -> { issue with invalid_record = issue.invalid_record + 1 }
  in
  { contents with issue }
;;

type kept_file = {
  cursor : Dated_jsonl.append_cursor;
  since : float;
  contents : contents;
}

(* A file nobody writes to any more drops its calls that are past their time
   once in this long, not on every read. *)
let prune_after_s = 3600.0

let calls_since since = List.filter (fun call -> call.ts >= since)

(* The calls of the file, and what to keep of it. A last row without its newline
   is counted and not kept: the next read finds the file changed. *)
let rec read_file ~retain_since path kept =
  let usable =
    match kept with
    | Some file when file.since <= retain_since -> Some file
    | Some _ | None -> None
  in
  match usable with
  | Some file
    when retain_since -. file.since <= prune_after_s
         && Dated_jsonl.append_cursor_unchanged file.cursor -> file.contents, kept
  | Some _ | None ->
    let add previous row =
      let contents = { previous with records = previous.records + 1 } in
      match row with
      | Dated_jsonl.Parsed json ->
        (match Trajectory.trajectory_line_of_json json with
         | Trajectory.Parsed_line (Tool_call entry) when entry.ts >= retain_since ->
           { contents with calls = call_of_entry entry :: contents.calls }
         | Parsed_line (Tool_call _ | Withheld_thinking _) | Skipped_line -> contents
         | Malformed_line -> damage contents `Record)
      | Dated_jsonl.Malformed_json _ -> damage contents `Json
    in
    let unread detail =
      Log.Keeper.warn "tool activity: %s was not read: %s" path detail;
      let base = match usable with
        | Some file -> file.contents
        | None -> empty_contents path
      in
      { base with issue = { base.issue with unreadable = true } }, usable
    in
    let init = match usable with
      | Some file -> { file.contents with calls = calls_since retain_since file.contents.calls }
      | None -> empty_contents path
    in
    (match
       Dated_jsonl.fold_private_file_appended_entries_result path
         ~cursor:(Option.map (fun file -> file.cursor) usable)
         ~init
         ~f:add
     with
     | Ok (Dated_jsonl.Appended ((contents, last_row), cursor)) ->
       Option.fold ~none:contents ~some:(add contents) last_row
       , Some { cursor; since = retain_since; contents }
     | Ok Dated_jsonl.Cursor_invalidated ->
       (match usable with
        | Some _ -> read_file ~retain_since path None
        | None -> unread "it changed while it was read")
     | Error error -> unread (Dated_jsonl.read_error_to_string error))

(* An answer stands for every cutoff that lets the same calls through. *)
type answer = {
  files : kept_file String_map.t;
  retained_after : float;
  retained_upto : float;
  after : float;  (** The newest call that was left out. *)
  upto : float;  (** The oldest call that was counted. *)
  activity : t;
}

type kept_keeper = {
  files : kept_file String_map.t Atomic.t;
  answers : answer list Atomic.t;
  mutable last_read_at : float;
}

(* One for each window a screen offers. *)
let answers_max = 4
let kept_keepers_mu = Mutex.create ()
let kept_keepers : (string, kept_keeper) Hashtbl.t = Hashtbl.create 16

let kept_keeper ~retain_since dir =
  let now = Time_compat.now () in
  Mutex.protect kept_keepers_mu (fun () ->
    Hashtbl.filter_map_inplace
      (fun _ keeper -> if keeper.last_read_at < retain_since then None else Some keeper)
      kept_keepers;
    match Hashtbl.find_opt kept_keepers dir with
    | Some keeper ->
      keeper.last_read_at <- now;
      keeper
    | None ->
      let keeper =
        { files = Atomic.make String_map.empty; answers = Atomic.make []; last_read_at = now }
      in
      Hashtbl.add kept_keepers dir keeper;
      keeper)

let trace_files dir =
  match Unix.opendir dir with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok []
  | exception Unix.Unix_error (err, _, _) -> Error (Unix.error_message err)
  | stream ->
    let rec collect paths =
      match Unix.readdir stream with
      | exception End_of_file -> Ok (List.sort String.compare paths)
      | name ->
        if Filename.check_suffix name ".jsonl" then collect (Filename.concat dir name :: paths)
        else collect paths
    in
    (try Fun.protect ~finally:(fun () -> Unix.closedir stream) (fun () -> collect [])
     with Unix.Unix_error (err, _, _) -> Error (Unix.error_message err))
;;

let answer_of_calls ~since ~retain_since files calls =
  let retained, expired = List.partition (fun call -> call.ts >= retain_since) calls in
  let resolved, conflicting_executions = coalesce ~since retained in
  let counted, left_out = List.partition (fun call -> call.ts >= since) resolved in
  let newest calls = List.fold_left (fun ts call -> Float.max ts call.ts) Float.neg_infinity calls in
  let oldest calls = List.fold_left (fun ts call -> Float.min ts call.ts) Float.infinity calls in
  { files
  ; retained_after = newest expired
  ; retained_upto = oldest retained
  ; after = newest left_out
  ; upto = oldest counted
  ; activity =
      { tools = tools_of_calls counted
      ; timeline = timeline_of_calls counted
      ; latest_ts = (match counted with [] -> None | _ :: _ -> Some (newest counted))
      ; issues = []; conflicting_executions; partial_read = conflicting_executions > 0
      }
  }

let read_with_observations ~masc_root ~keeper_name ~since ~retain_since =
  let absent ~trace_id:_ ~execution_id:_ ~recorded_at:_ = false in
  let retain_since = Float.min since retain_since in
  let dir = Trajectory.trajectories_dir masc_root keeper_name in
  let empty =
    { tools = []; timeline = []; latest_ts = None; issues = []; conflicting_executions = 0
    ; partial_read = false }
  in
  match trace_files dir with
  | Error detail ->
    Log.Keeper.warn "tool activity: cannot list %s: %s" dir detail;
    let issue = (empty_contents dir).issue in
    { empty with partial_read = true; issues = [{ issue with unreadable = true }] }, absent
  | Ok [] ->
    Mutex.protect kept_keepers_mu (fun () -> Hashtbl.remove kept_keepers dir);
    empty, absent
  | Ok paths ->
    let keeper = kept_keeper ~retain_since dir in
    let previous = Atomic.get keeper.files in
    let files, calls, issues =
      List.fold_left
        (fun (files, calls, issues) path ->
          let read, kept = read_file ~retain_since path (String_map.find_opt path previous) in
          let issue = read.issue in
          let damaged = issue.unreadable || Option.is_some issue.first_skipped_record in
          ( Option.fold ~none:files ~some:(fun file -> String_map.add path file files) kept
          , read.calls :: calls
          , if damaged then issue :: issues else issues ))
        (String_map.empty, [], []) paths
    in
    let files =
      if String_map.equal ( == ) previous files then previous
      else (
        (* Another read may have started from the same files. The first to
           finish is kept, and this answer comes from what was read here. *)
        ignore (Atomic.compare_and_set keeper.files previous files : bool);
        files)
    in
    let stands (answer : answer) =
      answer.files == files
      && retain_since > answer.retained_after && retain_since <= answer.retained_upto
      && since > answer.after && since <= answer.upto
    in
    let answers = Atomic.get keeper.answers in
    let activity =
      match List.find_opt stands answers with
     | Some answer -> answer.activity
     | None ->
       let answer = answer_of_calls ~since ~retain_since files (List.concat calls) in
       let same_files = List.filter (fun (other : answer) -> other.files == files) answers in
       ignore
         (Atomic.compare_and_set keeper.answers answers
            (answer :: List.take (answers_max - 1) same_files)
          : bool);
       answer.activity
    in
    if issues <> [] then { activity with partial_read = true; issues }, absent
    else if activity.partial_read then activity, absent
    else
      let seen = lazy (
        let ids = Hashtbl.create 64 in
        String_map.iter (fun path (file : kept_file) ->
          List.iter (fun (call : call) ->
            match call.execution_id with
            | Some id when call.ts >= since ->
              Hashtbl.replace ids (path, id, call.ts)
                (not (Hashtbl.mem ids (path,id,call.ts)) && Option.is_some call.disposition)
            | Some _ | None -> ()) file.contents.calls) files;
        ids) in
      let confirm ~trace_id ~execution_id ~recorded_at =
        let path = Trajectory.trajectory_path masc_root keeper_name trace_id in
        Hashtbl.find_opt (Lazy.force seen) (path,execution_id,recorded_at) = Some true in
      activity, confirm
;;

let read ~masc_root ~keeper_name ~since ~retain_since =
  fst (read_with_observations ~masc_root ~keeper_name ~since ~retain_since)
