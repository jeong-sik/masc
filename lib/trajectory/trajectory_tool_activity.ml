(* See trajectory_tool_activity.mli. *)

module String_map = Map.Make (String)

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

type t = {
  tools : tool_stat list;
  timeline : hourly_bucket list;
  latest_ts : float option;
  partial_read : bool;
}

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

(* What the counts need of a call. Its arguments and result are not kept. *)
type call = {
  ts : float;
  ts_iso : string;
  tool_name : string;
  duration_ms : int;
  failed : bool;
}

let call_of_entry (entry : Trajectory.tool_call_entry) =
  { ts = entry.ts
  ; ts_iso = entry.ts_iso
  ; tool_name = entry.tool_name
  ; duration_ms = entry.duration_ms
  ; failed = Option.is_some entry.error
  }

type tally = {
  durations : int list;
  failures : int;
  newest : call;
}

let tools_of_calls calls =
  let failure call = if call.failed then 1 else 0 in
  let add tallies call =
    String_map.update call.tool_name
      (function
       | None ->
         Some { durations = [ call.duration_ms ]; failures = failure call; newest = call }
       | Some tally ->
         Some
           { durations = call.duration_ms :: tally.durations
           ; failures = tally.failures + failure call
           ; newest = (if call.ts > tally.newest.ts then call else tally.newest)
           })
      tallies
  in
  let stat name tally =
    let durations = Array.of_list tally.durations in
    Array.sort Int.compare durations;
    let call_count = Array.length durations in
    { name
    ; call_count
    ; success_count = call_count - tally.failures
    ; failure_count = tally.failures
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
    let error = if call.failed then 1 else 0 in
    String_map.update hour
      (function
       | None -> Some { hour; call_count = 1; error_count = error }
       | Some (bucket : hourly_bucket) ->
         Some
           { bucket with
             call_count = bucket.call_count + 1
           ; error_count = bucket.error_count + error
           })
      buckets
  in
  List.fold_left add String_map.empty calls |> String_map.bindings |> List.map snd

type kept_file = {
  cursor : Dated_jsonl.append_cursor;
  since : float;  (** [calls] has every call of the file from this time on. *)
  calls : call list;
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
         && Dated_jsonl.append_cursor_unchanged file.cursor -> file.calls, kept, false
  | Some _ | None ->
    let add calls = function
      | Dated_jsonl.Parsed json ->
        (match Trajectory.tool_call_entry_of_json json with
         | Some entry when entry.ts >= retain_since -> call_of_entry entry :: calls
         | Some _ | None -> calls)
      | Dated_jsonl.Malformed_json _ -> calls
    in
    let unread detail =
      Log.Keeper.warn "tool activity: %s was not read: %s" path detail;
      match usable with
      | Some file -> file.calls, usable, true
      | None -> [], None, true
    in
    (match
       Dated_jsonl.fold_private_file_appended_entries_result path
         ~cursor:(Option.map (fun file -> file.cursor) usable)
         ~init:(Option.fold ~none:[] ~some:(fun file -> calls_since retain_since file.calls) usable)
         ~f:add
     with
     | Ok (Dated_jsonl.Appended ((calls, last_row), cursor)) ->
       Option.fold ~none:calls ~some:(add calls) last_row
       , Some { cursor; since = retain_since; calls }, false
     | Ok Dated_jsonl.Cursor_invalidated ->
       (match usable with
        | Some _ -> read_file ~retain_since path None
        | None -> unread "it changed while it was read")
     | Error error -> unread (Dated_jsonl.read_error_to_string error))

(* An answer stands for every cutoff that lets the same calls through. *)
type answer = {
  files : kept_file String_map.t;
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
  if Sys.file_exists dir then
    Sys.readdir dir |> Array.to_list
    |> List.filter_map (fun name ->
         if Filename.check_suffix name ".jsonl" then Some (Filename.concat dir name)
         else None)
  else []

let answer_of_calls ~since ~retained_since files calls =
  let counted, left_out = List.partition (fun call -> call.ts >= since) calls in
  let newest calls = List.fold_left (fun ts call -> Float.max ts call.ts) Float.neg_infinity calls in
  { files
  ; after = Float.max (Float.pred retained_since) (newest left_out)
  ; upto = List.fold_left (fun ts call -> Float.min ts call.ts) Float.infinity counted
  ; activity =
      { tools = tools_of_calls counted
      ; timeline = timeline_of_calls counted
      ; latest_ts = (match counted with [] -> None | _ :: _ -> Some (newest counted))
      ; partial_read = false
      }
  }

let read ~masc_root ~keeper_name ~since ~retain_since =
  let retain_since = Float.min since retain_since in
  let dir = Trajectory.trajectories_dir masc_root keeper_name in
  match trace_files dir with
  | [] ->
    Mutex.protect kept_keepers_mu (fun () -> Hashtbl.remove kept_keepers dir);
    { tools = []; timeline = []; latest_ts = None; partial_read = false }
  | paths ->
    let keeper = kept_keeper ~retain_since dir in
    let previous = Atomic.get keeper.files in
    let files, calls, partial_read =
      List.fold_left
        (fun (files, calls, partial_read) path ->
          let read, kept, unread =
            read_file ~retain_since path (String_map.find_opt path previous)
          in
          ( Option.fold ~none:files ~some:(fun file -> String_map.add path file files) kept
          , read :: calls
          , partial_read || unread ))
        (String_map.empty, [], false) paths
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
      answer.files == files && since > answer.after && since <= answer.upto
    in
    let answers = Atomic.get keeper.answers in
    let activity =
      match List.find_opt stands answers with
     | Some answer -> answer.activity
     | None ->
       let retained_since =
         String_map.fold (fun _ (file : kept_file) ts -> Float.max ts file.since) files retain_since
       in
       let answer = answer_of_calls ~since ~retained_since files (List.concat calls) in
       let same_files = List.filter (fun (other : answer) -> other.files == files) answers in
       ignore
         (Atomic.compare_and_set keeper.answers answers
            (answer :: List.take (answers_max - 1) same_files)
          : bool);
       answer.activity
    in
    if partial_read then { activity with partial_read = true } else activity
