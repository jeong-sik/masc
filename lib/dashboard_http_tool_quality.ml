(** Dashboard Tool Quality API — aggregate tool call quality metrics.

    Reads [.masc/tool_calls/] JSONL via {!Keeper_tool_call_log.read_recent}
    and produces summary statistics for dashboard consumption.

    @since 2.260.0 *)

(* The status is read back with the codec that wrote it
   ([Exec_core.process_status_of_json]) and classified by the module that
   owns the timeout convention ([Process_eio.exit_reason_of_status]). Matching
   the kind strings here had drifted from the producer: it looked for
   "signaled" and "timeout", which no tool output writes, so a signal and a
   timeout both fell to "unknown_error". *)
let classify_process_status (json : Yojson.Safe.t) : string option =
  match Json_util.assoc_member_opt "status" json with
  | None -> None
  | Some status ->
    let op = Safe_ops.json_string_opt "op" json |> Option.value ~default:"tool" in
    (match Exec_core.process_status_of_json status with
     | Error _ -> Some (Printf.sprintf "%s_status_unreadable" op)
     | Ok status ->
       (match Process_eio.exit_reason_of_status status with
        | Process_eio.Completed 0 -> None
        | Process_eio.Completed code -> Some (Printf.sprintf "%s_exit_%d" op code)
        | Process_eio.Timed_out -> Some (Printf.sprintf "%s_timeout" op)
        | Process_eio.Signaled signal -> Some (Printf.sprintf "%s_signaled_%d" op signal)
        | Process_eio.Stopped signal -> Some (Printf.sprintf "%s_stopped_%d" op signal)))

let classify_failure_output (output : string) : string =
  if String.length output = 0 then "empty_output"
  else
    match Yojson.Safe.from_string output with
    | j ->
      (match Safe_ops.json_string_opt "error" j with
       | Some error when String.trim error <> "" -> error
       | _ ->
         classify_process_status j |> Option.value ~default:"unknown_error")
    | exception Yojson.Json_error _ -> "unstructured_failure"

let bucket_key record field ~default =
  Safe_ops.json_string_opt field record |> Option.value ~default

let unknown_runtime_profile_bucket = "unknown_runtime_profile"

let runtime_bucket_key record =
  match Safe_ops.json_string_opt "runtime_profile" record with
  | Some value when String.trim value <> "" -> value
  | _ ->
    let runtime_contract = Option.value ~default:`Null (Json_util.assoc_member_opt "runtime_contract" record) in
    (match Safe_ops.json_string_opt "runtime_profile" runtime_contract with
     | Some value when String.trim value <> "" -> value
     | _ -> unknown_runtime_profile_bucket)

(* Split the two failure modes that previously collapsed to the
   bare "unknown" bucket so a non-zero count on either tells the
   operator a distinct producer fix: missing/non-bool field vs
   non-object record envelope. *)
let thinking_mode_of_record record =
  match record with
  | `Assoc fields ->
    (match List.assoc_opt "thinking_enabled" fields with
     | Some (`Bool true) -> "enabled"
     | Some (`Bool false) -> "disabled"
     | _ -> "<missing thinking_enabled field>")
  | _ -> "<non-object record envelope>"

type tool_record_outcome =
  | Settled of bool
  | Deferred
  | Unsettled
  | Lifecycle_event
  | Composition_summary
  | Malformed_outcome

(* Lifecycle markers are not invocation outcomes and never enter the quality
   denominator. Neither does a composition's summary row: each of its steps is
   already a [tool_call] row of its own, so counting the summary too would read
   one composition as the step count plus one calls. An invocation row's
   outcome is read by the rule every tool-call log reader shares
   ({!Tool_result.recorded_call_outcome}). *)
let tool_outcome_of_record record =
  let invocation () =
    match Tool_result.recorded_call_outcome record with
    | Tool_result.Recorded_succeeded -> Settled true
    | Tool_result.Recorded_failed -> Settled false
    | Tool_result.Recorded_deferred -> Deferred
    | Tool_result.Recorded_unsettled -> Unsettled
    | Tool_result.Recorded_malformed -> Malformed_outcome
  in
  match record with
  | `Assoc fields ->
    (match List.assoc_opt "record_kind" fields with
     | None -> invocation ()
     | Some (`String kind) ->
       (match Keeper_tool_call_log.record_kind_of_string kind with
        | Some Keeper_tool_call_log.Tool_call -> invocation ()
        | Some Keeper_tool_call_log.Composition_run -> Composition_summary
        | Some Keeper_tool_call_log.Lifecycle_event -> Lifecycle_event
        | None -> Malformed_outcome)
     | Some _ -> Malformed_outcome)
  | _ -> Malformed_outcome

(* Every invocation-result producer writes [result_bytes] (the [log_call]
   callers in keeper_hooks_agent_core, keeper_tool_composition_surface_observation
   and mcp_server_eio_call_tool all pass it). A result row without it is malformed:
   it is dropped from every aggregate and counted in [malformed]. Lifecycle
   markers are classified and excluded before this requirement is applied. *)
let result_bytes_of_record record =
  match record with
  | `Assoc fields ->
    (match List.assoc_opt "result_bytes" fields with
     | Some (`Int bytes) -> Some bytes
     | _ -> None)
  | _ -> None

let hour_key_of_record record =
  let hour_of_unix ts =
    if not (Float.is_finite ts) then "<invalid ts field>"
    else
      try
        let tm = Unix.gmtime ts in
        Printf.sprintf "%04d-%02d-%02dT%02d"
          (tm.Unix.tm_year + 1900)
          (tm.Unix.tm_mon + 1)
          tm.Unix.tm_mday
          tm.Unix.tm_hour
      with
      | Unix.Unix_error _ | Invalid_argument _ -> "<invalid ts field>"
  in
  match record with
  | `Assoc fields ->
    (match List.assoc_opt "ts" fields with
     | Some (`Float f) -> hour_of_unix f
     | Some (`Int i) -> hour_of_unix (Float.of_int i)
     | Some (`String s) when String.length s >= 13 -> String.sub s 0 13
     | Some (`String s) -> s
     | _ -> "<missing or non-numeric ts field>")
  | _ -> "<non-object record envelope>"

module String_map = Map.Make (String)

(* One hour of the trend: its calls and successes, and the bytes of the
   results those calls returned (the ledger rows' [result_bytes]). *)
type hour_entry =
  { hour_calls : int
  ; hour_successes : int
  ; hour_result_bytes : int
  }

type rate_entry =
  { calls : int
  ; successes : int
  }

type tool_entry =
  { calls : int
  ; successes : int
  ; total_ms : float
  ; truncated_count : int
  ; total_output_chars : int
  }

let empty_tool_entry =
  { calls = 0
  ; successes = 0
  ; total_ms = 0.0
  ; truncated_count = 0
  ; total_output_chars = 0
  }

let update_rate_map map key ok =
  let key = if String.trim key = "" then "unknown" else key in
  let cur =
    String_map.find_opt key map
    |> Option.value ~default:{ calls = 0; successes = 0 }
  in
  String_map.add
    key
    { calls = cur.calls + 1
    ; successes = cur.successes + (if ok then 1 else 0)
    }
    map

let update_hour_map map key ok result_bytes =
  let cur =
    String_map.find_opt key map
    |> Option.value
         ~default:{ hour_calls = 0; hour_successes = 0; hour_result_bytes = 0 }
  in
  String_map.add
    key
    { hour_calls = cur.hour_calls + 1
    ; hour_successes = cur.hour_successes + (if ok then 1 else 0)
    ; hour_result_bytes = cur.hour_result_bytes + result_bytes
    }
    map

type summary_acc =
  { total : int
  ; success : int
  ; hourly_trend : hour_entry String_map.t
  ; tool_stats : tool_entry String_map.t
  ; keeper_stats : rate_entry String_map.t
  ; runtime_stats : rate_entry String_map.t
  ; model_stats : rate_entry String_map.t
  ; lane_stats : rate_entry String_map.t
  ; thinking_mode_stats : rate_entry String_map.t
  ; tool_choice_stats : rate_entry String_map.t
  ; failure_cats : int String_map.t
  }

let empty_summary_acc =
  { total = 0
  ; success = 0
  ; hourly_trend = String_map.empty
  ; tool_stats = String_map.empty
  ; keeper_stats = String_map.empty
  ; runtime_stats = String_map.empty
  ; model_stats = String_map.empty
  ; lane_stats = String_map.empty
  ; thinking_mode_stats = String_map.empty
  ; tool_choice_stats = String_map.empty
  ; failure_cats = String_map.empty
  }

let dashboard_surface = "/api/v1/dashboard/tool-quality"

let source_metadata_fields () =
  Dashboard_tool_source_freshness.keeper_tool_call_io_fields
    ~dashboard_surface ()

(* What the records are a sample of: every call of the last [hours], or the
   most recent [n]. It used to travel as a label string beside an optional
   window and a limit, which could name one mode and carry the other's
   number. *)
type sampling =
  | Window_hours of float
  | Recent_n of int

let default_recent_n = 5000
let max_recent_n = 50_000
let min_window_hours = 0.1
let max_window_hours = 168.0

let select_sampling ?(n = default_recent_n) ?window_hours () =
  match window_hours with
  | Some hours when Float.is_finite hours && hours > 0.0 -> Window_hours hours
  | Some _ | None -> Recent_n n

(* The aggregate before it is rendered: the REST route writes it as JSON
   ([summary_to_json]) and Query.toolQuality as typed fields. A tool row is a
   rate row plus the latency and output size of its calls. *)
module Summary = struct
  type rate_row =
    { name : string
    ; calls : int
    ; success_pct : float
    }

  type tool_row =
    { rate : rate_row
    ; avg_ms : float
    ; output_truncated_count : int
    ; avg_output_chars : float
    }

  type failure_row =
    { category : string
    ; count : int
    }

  type hour_row =
    { hour : string
    ; hour_calls : int
    ; hour_success : int
    ; hour_success_rate : float
    ; hour_result_bytes : int
    }

  type t =
    { sampling : sampling
    ; generated_at : string
    ; total : int
    ; success : int
    ; failure : int
    ; deferred : int
    ; unsettled : int
    ; malformed : int
    ; success_rate : float
    ; by_tool : tool_row list
    ; by_keeper : rate_row list
    ; by_runtime : rate_row list
    ; by_model : rate_row list
    ; by_lane : rate_row list
    ; by_thinking_mode : rate_row list
    ; by_tool_choice : rate_row list
    ; failure_categories : failure_row list
    ; hourly_trend : hour_row list
    }
end

let rate_rows map : Summary.rate_row list =
  String_map.fold
    (fun name ({ calls; successes } : rate_entry) acc ->
      let success_pct =
        if calls > 0
        then Float.of_int successes /. Float.of_int calls *. 100.0
        else 0.0
      in
      (calls, { Summary.name; calls; success_pct }) :: acc)
    map
    []
  |> List.sort (fun (a, _) (b, _) -> Int.compare b a)
  |> List.map snd

(* The bounds a request is held to: a count in [1, max_recent_n] and a window
   in [min_window_hours, max_window_hours]. A window that is not a positive
   finite number selects the recent count. *)
let bounded_sampling ?n ?window_hours () =
  let n =
    Int.max 1 (Int.min max_recent_n (Option.value n ~default:default_recent_n))
  in
  let window_hours =
    match window_hours with
    | Some hours when Float.is_finite hours && hours > 0.0 ->
      Some (Float.max min_window_hours (Float.min max_window_hours hours))
    | Some _ | None -> None
  in
  select_sampling ~n ?window_hours ()

let sampling_fields = function
  | Window_hours hours ->
    [ ("sampling_mode", `String "window_hours")
    ; ("sample_limit", `Null)
    ; ("window_hours", `Float hours)
    ]
  | Recent_n n ->
    [ ("sampling_mode", `String "recent_n")
    ; ("sample_limit", `Int n)
    ; ("window_hours", `Null)
    ]

let empty_summary ~sampling ~deferred ~unsettled ~malformed : Summary.t =
  { Summary.sampling
  ; generated_at = Masc_domain.now_iso ()
  ; total = 0
  ; success = 0
  ; failure = 0
  ; deferred
  ; unsettled
  ; malformed
  ; success_rate = 0.0
  ; by_tool = []
  ; by_keeper = []
  ; by_runtime = []
  ; by_model = []
  ; by_lane = []
  ; by_thinking_mode = []
  ; by_tool_choice = []
  ; failure_categories = []
  ; hourly_trend = []
  }

type settled_row =
  { sr_ts : float
  ; sr_ok : bool
  ; sr_result_bytes : int
  ; sr_tool : string
  ; sr_keeper : string
  ; sr_duration_ms : float
  ; sr_was_truncated : bool
  ; sr_hour_key : string
  ; sr_runtime_key : string
  ; sr_model_key : string
  ; sr_lane_key : string
  ; sr_thinking_mode_key : string
  ; sr_tool_choice_key : string
  ; sr_failure_category : string option
  }

type projected_row =
  | Proj_settled of settled_row
  | Proj_deferred of float
  | Proj_unsettled of float
  | Proj_malformed of float

let projected_row_ts = function
  | Proj_settled row -> row.sr_ts
  | Proj_deferred ts | Proj_unsettled ts | Proj_malformed ts -> ts

let failure_output_of_record record =
  match record with
  | `Assoc fields ->
    (match List.assoc_opt "output" fields with
     | Some (`String s) -> s
     | Some (`Assoc [("_blob", `Assoc blob)]) ->
       (* Normalized blob object — failure classifier wants the
          preview (where the error JSON body lives) rather than
          the marker envelope. *)
       (match List.assoc_opt "preview" blob with
        | Some (`String p) -> p
        | _ -> "")
     | _ -> "")
  | _ -> ""

let project_record ~ts record : projected_row option =
  match tool_outcome_of_record record, result_bytes_of_record record with
  | (Lifecycle_event | Composition_summary), (None | Some _) -> None
  | (Settled _ | Deferred | Unsettled | Malformed_outcome), None ->
    Some (Proj_malformed ts)
  | Deferred, Some _ -> Some (Proj_deferred ts)
  | Unsettled, Some _ -> Some (Proj_unsettled ts)
  | Malformed_outcome, Some _ -> Some (Proj_malformed ts)
  | Settled ok, Some result_bytes ->
    (* [tool] and [keeper] become bucket keys in the dashboard
       histogram.  A bare "unknown" bucket appears in the same column
       as a legitimate tool named "unknown", so the operator cannot
       tell "the tool field was missing from N records" apart from
       "tool 'unknown' was invoked N times".  Use structured markers
       so a non-zero bucket on either is a producer-side fix
       signal. *)
    let tool =
      Safe_ops.json_string_opt "tool" record
      |> Option.value ~default:"<missing tool field>"
    in
    let keeper =
      Safe_ops.json_string_opt "keeper" record
      |> Option.value ~default:"<missing keeper field>"
    in
    let dur =
      match record with
      | `Assoc fields ->
        (match List.assoc_opt "duration_ms" fields with
         | Some (`Float f) when Float.is_finite f && f >= 0.0 -> f
         | Some (`Int i) when i >= 0 -> Float.of_int i
         | _ -> 0.0)
      | _ -> 0.0
    in
    let was_truncated =
      match record with
      | `Assoc fields -> Option.is_some (List.assoc_opt "truncated_to" fields)
      | _ -> false
    in
    let failure_category =
      if ok then None
      else Some (classify_failure_output (failure_output_of_record record))
    in
    Some
      (Proj_settled
         { sr_ts = ts
         ; sr_ok = ok
         ; sr_result_bytes = result_bytes
         ; sr_tool = tool
         ; sr_keeper = keeper
         ; sr_duration_ms = dur
         ; sr_was_truncated = was_truncated
         ; sr_hour_key = hour_key_of_record record
         ; sr_runtime_key = runtime_bucket_key record
         ; sr_model_key = bucket_key record "model" ~default:"unknown"
         ; sr_lane_key = bucket_key record "lane" ~default:"unknown"
         ; sr_thinking_mode_key = thinking_mode_of_record record
         ; sr_tool_choice_key = bucket_key record "tool_choice" ~default:"unknown"
         ; sr_failure_category = failure_category
         })

let fold_settled_row acc (row : settled_row) =
  let ok = row.sr_ok in
  let cur_tool =
    String_map.find_opt row.sr_tool acc.tool_stats
    |> Option.value ~default:empty_tool_entry
  in
  let tool_stats =
    String_map.add
      row.sr_tool
      { calls = cur_tool.calls + 1
      ; successes = cur_tool.successes + (if ok then 1 else 0)
      ; total_ms = cur_tool.total_ms +. row.sr_duration_ms
      ; truncated_count =
          cur_tool.truncated_count + (if row.sr_was_truncated then 1 else 0)
      ; total_output_chars = cur_tool.total_output_chars + row.sr_result_bytes
      }
      acc.tool_stats
  in
  let failure_cats =
    match row.sr_failure_category with
    | None -> acc.failure_cats
    | Some cat ->
      let cur_cat =
        String_map.find_opt cat acc.failure_cats |> Option.value ~default:0
      in
      String_map.add cat (cur_cat + 1) acc.failure_cats
  in
  { total = acc.total + 1
  ; success = acc.success + (if ok then 1 else 0)
  ; hourly_trend =
      update_hour_map acc.hourly_trend row.sr_hour_key ok row.sr_result_bytes
  ; tool_stats
  ; keeper_stats = update_rate_map acc.keeper_stats row.sr_keeper ok
  ; runtime_stats = update_rate_map acc.runtime_stats row.sr_runtime_key ok
  ; model_stats = update_rate_map acc.model_stats row.sr_model_key ok
  ; lane_stats = update_rate_map acc.lane_stats row.sr_lane_key ok
  ; thinking_mode_stats =
      update_rate_map acc.thinking_mode_stats row.sr_thinking_mode_key ok
  ; tool_choice_stats =
      update_rate_map acc.tool_choice_stats row.sr_tool_choice_key ok
  ; failure_cats
  }

let finish_summary ~sampling ~deferred ~unsettled ~malformed (acc : summary_acc)
  : Summary.t =
  if acc.total = 0 then
    empty_summary ~sampling ~deferred ~unsettled ~malformed
  else
  let total_n = acc.total in
  let success_n = acc.success in
  let rate =
    if total_n = 0 then 0.0
    else Float.of_int success_n /. Float.of_int total_n *. 100.0
  in
  (* Sort by call count descending *)
  let by_tool : Summary.tool_row list =
    String_map.fold
      (fun name { calls; successes; total_ms; truncated_count; total_output_chars } out ->
        let avg_ms =
          if calls > 0 then
            let v = total_ms /. Float.of_int calls in
            if Float.is_finite v then v else 0.0
          else 0.0
        in
        let success_pct =
          if calls > 0
          then Float.of_int successes /. Float.of_int calls *. 100.0
          else 0.0
        in
        let avg_output =
          if calls > 0
          then Float.of_int total_output_chars /. Float.of_int calls
          else 0.0
        in
        ( calls
        , { Summary.rate = { Summary.name; calls; success_pct }
          ; avg_ms = Float.round (avg_ms *. 10.0) /. 10.0
          ; output_truncated_count = truncated_count
          ; avg_output_chars = Float.round (avg_output *. 10.0) /. 10.0
          } )
        :: out)
      acc.tool_stats
      []
    |> List.sort (fun (a, _) (b, _) -> Int.compare b a)
    |> List.map snd
  in
  let failure_categories : Summary.failure_row list =
    String_map.fold
      (fun category count out ->
        (count, { Summary.category; count }) :: out)
      acc.failure_cats
      []
    |> List.sort (fun (a, _) (b, _) -> Int.compare b a)
    |> List.map snd
  in
  let hourly_trend : Summary.hour_row list =
    String_map.fold
      (fun hour
           ({ hour_calls; hour_successes; hour_result_bytes } : hour_entry)
           out ->
        let pct =
          if hour_calls > 0
          then Float.of_int hour_successes /. Float.of_int hour_calls *. 100.0
          else 0.0
        in
        ( hour
        , { Summary.hour
          ; hour_calls
          ; hour_success = hour_successes
          ; hour_success_rate = Float.round (pct *. 10.0) /. 10.0
          ; hour_result_bytes
          } )
        :: out)
      acc.hourly_trend
      []
    |> List.sort (fun (a, _) (b, _) -> String.compare a b)
    |> List.map snd
  in
  { Summary.sampling
  ; generated_at = Masc_domain.now_iso ()
  ; total = total_n
  ; success = success_n
  ; failure = total_n - success_n
  ; deferred
  ; unsettled
  ; malformed
  ; success_rate = Float.round (rate *. 100.0) /. 100.0
  ; by_tool
  ; by_keeper = rate_rows acc.keeper_stats
  ; by_runtime = rate_rows acc.runtime_stats
  ; by_model = rate_rows acc.model_stats
  ; by_lane = rate_rows acc.lane_stats
  ; by_thinking_mode = rate_rows acc.thinking_mode_stats
  ; by_tool_choice = rate_rows acc.tool_choice_stats
  ; failure_categories
  ; hourly_trend
  }

let summary_to_json (summary : Summary.t) : Yojson.Safe.t =
  let { Summary.sampling
      ; generated_at
      ; total
      ; success
      ; failure
      ; deferred
      ; unsettled
      ; malformed
      ; success_rate
      ; by_tool
      ; by_keeper
      ; by_runtime
      ; by_model
      ; by_lane
      ; by_thinking_mode
      ; by_tool_choice
      ; failure_categories
      ; hourly_trend
      }
    =
    summary
  in
  let rate_fields ({ name; calls; success_pct } : Summary.rate_row) =
    [ ("name", `String name)
    ; ("calls", `Int calls)
    ; ("success_pct", `Float success_pct)
    ]
  in
  let rates rows = `List (List.map (fun row -> `Assoc (rate_fields row)) rows) in
  let tool_json
        ({ rate; avg_ms; output_truncated_count; avg_output_chars } : Summary.tool_row)
    =
    `Assoc
      (rate_fields rate
       @ [ ("avg_ms", `Float avg_ms)
         ; ("output_truncated_count", `Int output_truncated_count)
         ; ("avg_output_chars", `Float avg_output_chars)
         ])
  in
  let failure_json ({ category; count } : Summary.failure_row) =
    `Assoc [ ("category", `String category); ("count", `Int count) ]
  in
  let hour_json
        ({ hour; hour_calls; hour_success; hour_success_rate; hour_result_bytes } :
          Summary.hour_row)
    =
    `Assoc
      [ ("hour", `String hour)
      ; ("calls", `Int hour_calls)
      ; ("success", `Int hour_success)
      ; ("success_rate", `Float hour_success_rate)
      ; ("result_bytes", `Int hour_result_bytes)
      ]
  in
  `Assoc
    (source_metadata_fields ()
     @ [ ("generated_at", `String generated_at) ]
     @ sampling_fields sampling
     @ [ ("total", `Int total)
       ; ("success", `Int success)
       ; ("failure", `Int failure)
       ; ("deferred", `Int deferred)
       ; ("unsettled", `Int unsettled)
       ; ("malformed", `Int malformed)
       ; ("success_rate", `Float success_rate)
       ; ("by_tool", `List (List.map tool_json by_tool))
       ; ("by_keeper", rates by_keeper)
       ; ("by_runtime", rates by_runtime)
       ; ("by_model", rates by_model)
       ; ("by_lane", rates by_lane)
       ; ("by_thinking_mode", rates by_thinking_mode)
       ; ("by_tool_choice", rates by_tool_choice)
       ; ("failure_categories", `List (List.map failure_json failure_categories))
       ; ("hourly_trend", `List (List.map hour_json hourly_trend))
       ])

let summarize ~sampling records : Summary.t =
  let deferred, unsettled, malformed, acc =
    List.fold_left
      (fun (deferred, unsettled, malformed, acc) record ->
        match project_record ~ts:0.0 record with
        | None -> deferred, unsettled, malformed, acc
        | Some (Proj_settled row) ->
          deferred, unsettled, malformed, fold_settled_row acc row
        | Some (Proj_deferred _) -> deferred + 1, unsettled, malformed, acc
        | Some (Proj_unsettled _) -> deferred, unsettled + 1, malformed, acc
        | Some (Proj_malformed _) -> deferred, unsettled, malformed + 1, acc)
      (0, 0, 0, empty_summary_acc)
      records
  in
  finish_summary ~sampling ~deferred ~unsettled ~malformed acc

let log_write_generation = Atomic.make 0

let (_tool_call_log_written_sub : unit -> unit) =
  Keeper_tool_call_log.subscribe_written (fun _ ->
    Atomic.incr log_write_generation)

type dir_stamp =
  { ds_dev : int
  ; ds_ino : int
  ; ds_mtime : float
  ; ds_ctime : float
  ; ds_perm : int
  ; ds_uid : int
  ; ds_gid : int
  }

type dir_observation =
  | Dir_missing
  | Dir_present of dir_stamp
  | Dir_unusable

type file_stamp =
  { fs_dev : int
  ; fs_ino : int
  ; fs_size : int
  ; fs_mtime : float
  ; fs_ctime : float
  ; fs_perm : int
  ; fs_uid : int
  ; fs_gid : int
  }

type file_observation =
  | File_missing
  | File_present of file_stamp
  | File_unusable

let settle_window_s = 0.05

let is_settled ~now ~mtime ~ctime =
  now -. mtime >= settle_window_s && now -. ctime >= settle_window_s

let observe_dir path =
  match Unix.lstat path with
  | { Unix.st_kind = Unix.S_DIR
    ; st_dev; st_ino; st_mtime; st_ctime; st_perm; st_uid; st_gid; _ } ->
    Dir_present
      { ds_dev = st_dev; ds_ino = st_ino; ds_mtime = st_mtime; ds_ctime = st_ctime
      ; ds_perm = st_perm; ds_uid = st_uid; ds_gid = st_gid }
  | { Unix.st_kind =
        Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK
    ; _ } -> Dir_unusable
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Dir_missing
  | exception Unix.Unix_error _ -> Dir_unusable

let dir_stamp_equal (a : dir_stamp) (b : dir_stamp) =
  a.ds_dev = b.ds_dev
  && a.ds_ino = b.ds_ino
  && Float.equal a.ds_mtime b.ds_mtime
  && Float.equal a.ds_ctime b.ds_ctime
  && a.ds_perm = b.ds_perm
  && a.ds_uid = b.ds_uid
  && a.ds_gid = b.ds_gid

let dir_obs_settled_equal ~now a b =
  match a, b with
  | Dir_missing, Dir_missing -> true
  | Dir_present sa, Dir_present sb ->
    dir_stamp_equal sa sb && is_settled ~now ~mtime:sb.ds_mtime ~ctime:sb.ds_ctime
  | Dir_unusable, (Dir_missing | Dir_present _ | Dir_unusable)
  | (Dir_missing | Dir_present _), Dir_unusable
  | Dir_missing, Dir_present _
  | Dir_present _, Dir_missing -> false

let observe_optional_file path =
  match Unix.lstat path with
  | { Unix.st_kind = Unix.S_REG
    ; st_dev; st_ino; st_size; st_mtime; st_ctime; st_perm; st_uid; st_gid; _ } ->
    File_present
      { fs_dev = st_dev; fs_ino = st_ino; fs_size = st_size
      ; fs_mtime = st_mtime; fs_ctime = st_ctime
      ; fs_perm = st_perm; fs_uid = st_uid; fs_gid = st_gid }
  | { Unix.st_kind =
        Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK
    ; _ } -> File_unusable
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> File_missing
  | exception Unix.Unix_error _ -> File_unusable

let file_stamp_equal (a : file_stamp) (b : file_stamp) =
  a.fs_dev = b.fs_dev
  && a.fs_ino = b.fs_ino
  && a.fs_size = b.fs_size
  && Float.equal a.fs_mtime b.fs_mtime
  && Float.equal a.fs_ctime b.fs_ctime
  && a.fs_perm = b.fs_perm
  && a.fs_uid = b.fs_uid
  && a.fs_gid = b.fs_gid

let file_obs_settled_equal ~now a b =
  match a, b with
  | File_missing, File_missing -> true
  | File_present sa, File_present sb ->
    file_stamp_equal sa sb && is_settled ~now ~mtime:sb.fs_mtime ~ctime:sb.fs_ctime
  | File_unusable, (File_missing | File_present _ | File_unusable)
  | (File_missing | File_present _), File_unusable
  | File_missing, File_present _
  | File_present _, File_missing -> false

let lstat_regular_file path =
  match observe_optional_file path with
  | File_present st -> Some st
  | File_missing | File_unusable -> None

let ts_of_record = function
  | `Assoc fields ->
    (match List.assoc_opt "ts" fields with
     | Some (`Float f) -> Some f
     | Some (`Int i) -> Some (Float.of_int i)
     | Some _ | None -> None)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> None

let fold_window_day_entry rows = function
  | Dated_jsonl.Malformed_json _ -> rows
  | Dated_jsonl.Parsed json ->
    (match ts_of_record json with
     | None -> rows
     | Some ts ->
       (match project_record ~ts json with
        | Some projected -> projected :: rows
        | None -> rows))

let month_dirs_for ~base_dir (days : Dated_jsonl_kept_days.day list) =
  let rec collect seen acc = function
    | [] -> List.rev acc
    | (day : Dated_jsonl_kept_days.day) :: rest ->
      if String.length day.date >= 7 then
        let month = String.sub day.date 0 7 in
        if List.exists (String.equal month) seen then collect seen acc rest
        else collect (month :: seen) (Filename.concat base_dir month :: acc) rest
      else collect seen acc rest
  in
  collect [] [] days

let days_range_dates = function
  | [] -> None
  | (first : Dated_jsonl_kept_days.day) :: rest ->
    let last = List.fold_left (fun _ d -> d) first rest in
    Some (first.date, last.date)

let capture_dir_observations ~now paths =
  let rec loop acc = function
    | [] -> Some (List.rev acc)
    | path :: rest ->
      (match observe_dir path with
       | Dir_missing -> loop ((path, Dir_missing) :: acc) rest
       | Dir_present st when is_settled ~now ~mtime:st.ds_mtime ~ctime:st.ds_ctime ->
         loop ((path, Dir_present st) :: acc) rest
       | Dir_present _ | Dir_unusable -> None)
  in
  loop [] paths

let capture_file_stamps ~now_before ~now_after paths =
  let rec loop acc = function
    | [] -> Some (List.rev acc)
    | path :: rest ->
      (match lstat_regular_file path with
       | Some st
         when is_settled ~now:now_before ~mtime:st.fs_mtime ~ctime:st.fs_ctime
              && is_settled ~now:now_after ~mtime:st.fs_mtime ~ctime:st.fs_ctime ->
         loop ((path, st) :: acc) rest
       | Some _ | None -> None)
  in
  loop [] paths

type window_stamps =
  { ws_gen : int
  ; ws_root_obs : dir_observation
  ; ws_month_obs : (string * dir_observation) list
  ; ws_file_stamps : (string * file_stamp) list
  }

type cached_window_store =
  { cws_kept : projected_row list Dated_jsonl_kept_days.t
  ; cws_stamps : window_stamps option
  }

type cached_window_summary =
  { cws_summary_kept : projected_row list Dated_jsonl_kept_days.t
  ; cws_excluded_max_ts : float
  ; cws_included_min_ts : float
  ; cws_summary : Summary.t
  }

let window_store_cache_max = 16
let window_summary_cache_max = 16
let window_cache_mu = Stdlib.Mutex.create ()
let window_store_cache : (string * string list, cached_window_store) Hashtbl.t =
  Hashtbl.create 8
let window_summary_cache : (string * float, cached_window_summary) Hashtbl.t =
  Hashtbl.create 8

let window_stamps_match ~now ~gen ~base_dir (stamps : window_stamps) =
  stamps.ws_gen = gen
  && dir_obs_settled_equal ~now stamps.ws_root_obs (observe_dir base_dir)
  && List.for_all
       (fun (dir_path, expected) ->
         dir_obs_settled_equal ~now expected (observe_dir dir_path))
       stamps.ws_month_obs
  && List.for_all
       (fun (file_path, expected) ->
         match lstat_regular_file file_path with
         | Some observed ->
           file_stamp_equal expected observed
           && is_settled ~now ~mtime:observed.fs_mtime ~ctime:observed.fs_ctime
         | None -> false)
       stamps.ws_file_stamps

let clear_window_cache base_dir =
  Stdlib.Mutex.protect window_cache_mu (fun () ->
    let store_keys =
      Hashtbl.fold
        (fun ((dir, _) as key) _ acc ->
          if String.equal dir base_dir then key :: acc else acc)
        window_store_cache []
    in
    List.iter (Hashtbl.remove window_store_cache) store_keys;
    let to_remove =
      Hashtbl.fold
        (fun ((dir, _) as key) _ acc ->
          if String.equal dir base_dir then key :: acc else acc)
        window_summary_cache []
    in
    List.iter (Hashtbl.remove window_summary_cache) to_remove)

let summarize_window_kept ~hours ~since_ts kept =
  let deferred = ref 0 in
  let unsettled = ref 0 in
  let malformed = ref 0 in
  let acc = ref empty_summary_acc in
  let excluded_max_ts = ref Float.neg_infinity in
  let included_min_ts = ref Float.infinity in
  let all_finite = ref (Float.is_finite since_ts) in
  Dated_jsonl_kept_days.fold kept ~init:() ~f:(fun () _day rows ->
    List.iter
      (fun row ->
        let ts = projected_row_ts row in
        if not (Float.is_finite ts) then all_finite := false;
        if ts >= since_ts then (
          if Float.compare ts !included_min_ts < 0 then included_min_ts := ts;
          match row with
          | Proj_settled s -> acc := fold_settled_row !acc s
          | Proj_deferred _ -> incr deferred
          | Proj_unsettled _ -> incr unsettled
          | Proj_malformed _ -> incr malformed)
        else if Float.compare ts !excluded_max_ts > 0 then
          excluded_max_ts := ts)
      rows);
  let summary =
    finish_summary
      ~sampling:(Window_hours hours)
      ~deferred:!deferred
      ~unsettled:!unsettled
      ~malformed:!malformed
      !acc
  in
  summary, !all_finite, !excluded_max_ts, !included_min_ts

let aggregate_window_hours hours : (Summary.t, Keeper_tool_call_log.index_error) result =
  let fallback () =
    match Keeper_tool_call_log.read_window_result ~window_hours:hours () with
    | Ok records -> Ok (summarize ~sampling:(Window_hours hours) records)
    | Error (Keeper_tool_call_log.Index_unavailable _ as error) -> Error error
  in
  if not (Float.is_finite hours) || hours <= 0.0 then
    Ok (empty_summary ~sampling:(Window_hours hours) ~deferred:0 ~unsettled:0 ~malformed:0)
  else
    match Keeper_tool_call_log.store () with
    | None ->
      Error
        (Keeper_tool_call_log.Index_unavailable
           "keeper tool-call log store is not initialized")
    | Some store ->
      let now = Time_compat.now () in
      let since_ts = now -. (hours *. Masc_time_constants.hour) in
      if not (Float.is_finite now && Float.is_finite since_ts)
         || since_ts < 0.0
         || now < 0.0
      then fallback ()
      else
        let base_dir = Dated_jsonl.base_dir store in
        let days = Dated_jsonl_kept_days.days_between ~since:since_ts ~until:now in
        let days_dates =
          List.map (fun (day : Dated_jsonl_kept_days.day) -> day.date) days
        in
        let store_key = (base_dir, days_dates) in
        let prior =
          Stdlib.Mutex.protect window_cache_mu (fun () ->
            Hashtbl.find_opt window_store_cache store_key)
        in
        let now_before = Unix.gettimeofday () in
        let gen_before = Atomic.get log_write_generation in
        let warm_kept =
          match prior with
          | Some cached ->
            (match cached.cws_stamps with
             | Some stamps
               when window_stamps_match ~now:now_before ~gen:gen_before ~base_dir stamps ->
               Some cached.cws_kept
             | Some _ | None -> None)
          | None -> None
        in
        let kept_result =
          match warm_kept with
          | Some kept -> Ok kept
          | None ->
            let month_dirs = month_dirs_for ~base_dir days in
            let root_before = observe_dir base_dir in
            let months_before = capture_dir_observations ~now:now_before month_dirs in
            let previous_kept =
              match prior with
              | Some cached -> cached.cws_kept
              | None -> Dated_jsonl_kept_days.empty
            in
            (match
               Dated_jsonl_kept_days.refresh
                 store
                 ~days
                 ~init:[]
                 ~f:fold_window_day_entry
                 previous_kept
             with
             | Ok kept ->
               let now_after = Unix.gettimeofday () in
               let gen_after = Atomic.get log_write_generation in
               let stamps =
                 if gen_before <> gen_after then None
                 else
                   match root_before, months_before, days_range_dates days with
                   | Dir_unusable, (None | Some _), (None | Some _)
                   | (Dir_missing | Dir_present _), None, (None | Some _)
                   | (Dir_missing | Dir_present _), Some _, None -> None
                   | (Dir_missing | Dir_present _) as root_before
                   , Some months_before
                   , Some (since, until) ->
                     let root_after = observe_dir base_dir in
                     if not
                          (dir_obs_settled_equal ~now:now_before root_before root_after
                           && dir_obs_settled_equal ~now:now_after root_before root_after)
                     then None
                     else
                       (match
                          Dated_jsonl.range_day_file_paths_result store ~since ~until
                        with
                        | Error _ -> None
                        | Ok paths ->
                          let months_ok =
                            List.for_all
                              (fun (dir_path, expected) ->
                                let after = observe_dir dir_path in
                                dir_obs_settled_equal ~now:now_before expected after
                                && dir_obs_settled_equal ~now:now_after expected after)
                              months_before
                          in
                          if not months_ok then None
                          else
                            (match capture_file_stamps ~now_before ~now_after paths with
                             | None -> None
                             | Some ws_file_stamps ->
                               Some
                                 { ws_gen = gen_after
                                 ; ws_root_obs = root_after
                                 ; ws_month_obs = months_before
                                 ; ws_file_stamps
                                 }))
               in
               Stdlib.Mutex.protect window_cache_mu (fun () ->
                 if not (Hashtbl.mem window_store_cache store_key)
                    && Hashtbl.length window_store_cache >= window_store_cache_max
                 then (
                   Hashtbl.clear window_store_cache;
                   Hashtbl.clear window_summary_cache);
                 Hashtbl.replace
                   window_store_cache
                   store_key
                   { cws_kept = kept; cws_stamps = stamps });
               Ok kept
             | Error (Dated_jsonl.Io_error { operation = Dated_jsonl.Read_file; _ }) ->
               clear_window_cache base_dir;
               Error `Fallback
             | Error
                 (( Dated_jsonl.Invalid_offset _
                  | Dated_jsonl.Invalid_date_range _
                  | Dated_jsonl.Not_a_directory _
                  | Dated_jsonl.Invalid_layout_entry _
                  | Dated_jsonl.Non_regular_file _
                  | Dated_jsonl.Io_error
                      { operation =
                          Dated_jsonl.Inspect
                          | Dated_jsonl.List_directory
                          | Dated_jsonl.Open_file
                      ; _
                      } ) as detail) ->
               clear_window_cache base_dir;
               Error
                 (`Index
                    (Keeper_tool_call_log.Index_unavailable
                       (Dated_jsonl.read_error_to_string detail))))
        in
        (match kept_result with
         | Error `Fallback -> fallback ()
         | Error (`Index err) -> Error err
         | Ok kept ->
           let key = (base_dir, hours) in
           let cached_summary =
             Stdlib.Mutex.protect window_cache_mu (fun () ->
               match Hashtbl.find_opt window_summary_cache key with
               | Some entry
                 when entry.cws_summary_kept == kept
                      && Float.compare since_ts entry.cws_excluded_max_ts > 0
                      && Float.compare since_ts entry.cws_included_min_ts <= 0 ->
                 Some { entry.cws_summary with Summary.generated_at = Masc_domain.now_iso () }
               | Some _ | None -> None)
           in
           (match cached_summary with
            | Some summary -> Ok summary
            | None ->
              let summary, all_finite, excluded_max_ts, included_min_ts =
                summarize_window_kept ~hours ~since_ts kept
              in
              if all_finite then
                Stdlib.Mutex.protect window_cache_mu (fun () ->
                  if not (Hashtbl.mem window_summary_cache key)
                     && Hashtbl.length window_summary_cache >= window_summary_cache_max
                  then Hashtbl.clear window_summary_cache;
                  Hashtbl.replace
                    window_summary_cache
                    key
                    { cws_summary_kept = kept
                    ; cws_excluded_max_ts = excluded_max_ts
                    ; cws_included_min_ts = included_min_ts
                    ; cws_summary = summary
                    });
              Ok summary))

type recent_ledger_stamps =
  { rls_gen : int
  ; rls_today : string
  ; rls_root_obs : dir_observation
  ; rls_month_obs : (string * dir_observation) list
  ; rls_file_stamps : (string * file_stamp) list
  ; rls_db_obs : file_observation
  ; rls_wal_obs : file_observation
  ; rls_shm_obs : file_observation
  ; rls_continuity_dir_obs : dir_observation
  ; rls_continuity_stamps : (string * file_stamp) list
  }

type cached_recent_summary =
  { crs_stamps : recent_ledger_stamps
  ; crs_summary : Summary.t
  }

let recent_summary_cache_max = 16
let recent_max_tracked_months = 64
let recent_max_tracked_files = 1024
let recent_max_tracked_continuity_files = 2048
let recent_summary_mu = Stdlib.Mutex.create ()
let recent_summary_cache : (string * int, cached_recent_summary) Hashtbl.t = Hashtbl.create 8

let is_month_dir_name name =
  String.length name = 7
  && Char.equal name.[4] '-'
  && let is_digit c = c >= '0' && c <= '9' in
     is_digit name.[0] && is_digit name.[1] && is_digit name.[2] && is_digit name.[3]
     && is_digit name.[5] && is_digit name.[6]

let file_stamps_all_settled_match ~now stamps =
  List.for_all
    (fun (fpath, expected) ->
      match lstat_regular_file fpath with
      | Some observed ->
        file_stamp_equal expected observed
        && is_settled ~now ~mtime:observed.fs_mtime ~ctime:observed.fs_ctime
      | None -> false)
    stamps

let recent_stamps_match
      ~now
      ~today
      ~gen
      ~base_dir
      ~db_path
      ~wal_path
      ~shm_path
      ~continuity_dir
      (stamps : recent_ledger_stamps)
  =
  stamps.rls_gen = gen
  && String.equal stamps.rls_today today
  && dir_obs_settled_equal ~now stamps.rls_root_obs (observe_dir base_dir)
  && file_obs_settled_equal ~now stamps.rls_db_obs (observe_optional_file db_path)
  && file_obs_settled_equal ~now stamps.rls_wal_obs (observe_optional_file wal_path)
  && file_obs_settled_equal ~now stamps.rls_shm_obs (observe_optional_file shm_path)
  && dir_obs_settled_equal ~now stamps.rls_continuity_dir_obs (observe_dir continuity_dir)
  && file_stamps_all_settled_match ~now stamps.rls_continuity_stamps
  && List.for_all
       (fun (mpath, expected) ->
         dir_obs_settled_equal ~now expected (observe_dir mpath))
       stamps.rls_month_obs
  && file_stamps_all_settled_match ~now stamps.rls_file_stamps

let capture_continuity_stamps ~now_before ~now_after continuity_dir =
  match observe_dir continuity_dir with
  | Dir_missing -> Some (Dir_missing, [])
  | Dir_unusable -> None
  | Dir_present cst
    when is_settled ~now:now_before ~mtime:cst.ds_mtime ~ctime:cst.ds_ctime
         && is_settled ~now:now_after ~mtime:cst.ds_mtime ~ctime:cst.ds_ctime ->
    let entries =
      try Some (Sys.readdir continuity_dir |> Array.to_list)
      with Sys_error _ | Unix.Unix_error _ -> None
    in
    (match entries with
     | None -> None
     | Some names ->
       let rec walk acc count = function
         | [] -> Some (Dir_present cst, List.rev acc)
         | name :: rest ->
           if count >= recent_max_tracked_continuity_files then None
           else
             let cpath = Filename.concat continuity_dir name in
             (match lstat_regular_file cpath with
              | Some fst
                when is_settled ~now:now_before ~mtime:fst.fs_mtime ~ctime:fst.fs_ctime
                     && is_settled ~now:now_after ~mtime:fst.fs_mtime ~ctime:fst.fs_ctime ->
                walk ((cpath, fst) :: acc) (count + 1) rest
              | Some _ | None -> None)
       in
       walk [] 0 names)
  | Dir_present _ -> None

let capture_recent_stamps
      ~now_before
      ~now_after
      ~today_before
      ~gen
      ~base_dir
      ~root_before
      ~db_path
      ~wal_path
      ~shm_path
      ~continuity_dir
  =
  let today_after = Jsonl_writer.day_key ~ts:now_after in
  let root_after = observe_dir base_dir in
  let db_obs = observe_optional_file db_path in
  let wal_obs = observe_optional_file wal_path in
  let shm_obs = observe_optional_file shm_path in
  let files_settled =
    String.equal today_before today_after
    && file_obs_settled_equal ~now:now_before db_obs db_obs
    && file_obs_settled_equal ~now:now_after db_obs db_obs
    && file_obs_settled_equal ~now:now_before wal_obs wal_obs
    && file_obs_settled_equal ~now:now_after wal_obs wal_obs
    && file_obs_settled_equal ~now:now_before shm_obs shm_obs
    && file_obs_settled_equal ~now:now_after shm_obs shm_obs
  in
  if not
       (files_settled
        && dir_obs_settled_equal ~now:now_before root_before root_after
        && dir_obs_settled_equal ~now:now_after root_before root_after)
  then None
  else
    match capture_continuity_stamps ~now_before ~now_after continuity_dir with
    | None -> None
    | Some (continuity_dir_obs, continuity_stamps) ->
      (match root_after with
       | Dir_missing ->
         Some
           { rls_gen = gen
           ; rls_today = today_after
           ; rls_root_obs = Dir_missing
           ; rls_month_obs = []
           ; rls_file_stamps = []
           ; rls_db_obs = db_obs
           ; rls_wal_obs = wal_obs
           ; rls_shm_obs = shm_obs
           ; rls_continuity_dir_obs = continuity_dir_obs
           ; rls_continuity_stamps = continuity_stamps
           }
       | Dir_unusable -> None
       | Dir_present _ ->
         let entries =
           try Some (Sys.readdir base_dir |> Array.to_list)
           with Sys_error _ | Unix.Unix_error _ -> None
         in
         (match entries with
          | None -> None
          | Some names ->
            let month_names = List.filter is_month_dir_name names in
            let rec walk_months macc facc mcount fcount = function
              | [] ->
                Some
                  { rls_gen = gen
                  ; rls_today = today_after
                  ; rls_root_obs = root_after
                  ; rls_month_obs = List.rev macc
                  ; rls_file_stamps = List.rev facc
                  ; rls_db_obs = db_obs
                  ; rls_wal_obs = wal_obs
                  ; rls_shm_obs = shm_obs
                  ; rls_continuity_dir_obs = continuity_dir_obs
                  ; rls_continuity_stamps = continuity_stamps
                  }
              | mname :: rest ->
                if mcount >= recent_max_tracked_months then None
                else
                  let mpath = Filename.concat base_dir mname in
                  (match observe_dir mpath with
                   | Dir_present mst
                     when is_settled ~now:now_before ~mtime:mst.ds_mtime ~ctime:mst.ds_ctime
                          && is_settled ~now:now_after ~mtime:mst.ds_mtime ~ctime:mst.ds_ctime ->
                     let fnames_opt =
                       try Some (Sys.readdir mpath |> Array.to_list)
                       with Sys_error _ | Unix.Unix_error _ -> None
                     in
                     (match fnames_opt with
                      | None -> None
                      | Some fnames ->
                        let rec walk_files facc fcount = function
                          | [] -> Some (facc, fcount)
                          | fname :: frest ->
                            if not (Filename.check_suffix fname ".jsonl") then
                              walk_files facc fcount frest
                            else if fcount >= recent_max_tracked_files then None
                            else
                              let fpath = Filename.concat mpath fname in
                              (match lstat_regular_file fpath with
                               | Some fst
                                 when is_settled ~now:now_before ~mtime:fst.fs_mtime ~ctime:fst.fs_ctime
                                      && is_settled ~now:now_after ~mtime:fst.fs_mtime ~ctime:fst.fs_ctime ->
                                 walk_files ((fpath, fst) :: facc) (fcount + 1) frest
                               | Some _ | None -> None)
                        in
                        (match walk_files facc fcount fnames with
                         | None -> None
                         | Some (facc, fcount) ->
                           walk_months ((mpath, Dir_present mst) :: macc) facc (mcount + 1) fcount rest))
                   | Dir_present _ | Dir_missing | Dir_unusable -> None)
            in
            walk_months [] [] 0 0 month_names))

let aggregate_recent_n n : (Summary.t, Keeper_tool_call_log.index_error) result =
  if n <= 0 then
    Ok (empty_summary ~sampling:(Recent_n n) ~deferred:0 ~unsettled:0 ~malformed:0)
  else
    match Keeper_tool_call_log.store () with
    | None ->
      Ok (empty_summary ~sampling:(Recent_n n) ~deferred:0 ~unsettled:0 ~malformed:0)
    | Some store ->
      let base_dir = Dated_jsonl.base_dir store in
      let db_path = Keeper_tool_call_index.database_path ~ledger_dir:base_dir in
      let wal_path = db_path ^ "-wal" in
      let shm_path = db_path ^ "-shm" in
      let continuity_dir = Filename.concat base_dir ".continuity" in
      let key = (base_dir, n) in
      let now_before = Unix.gettimeofday () in
      let today_before = Jsonl_writer.day_key ~ts:now_before in
      let gen_before = Atomic.get log_write_generation in
      let cached =
        let entry_opt =
          Stdlib.Mutex.protect recent_summary_mu (fun () ->
            Hashtbl.find_opt recent_summary_cache key)
        in
        match entry_opt with
        | Some entry
          when recent_stamps_match
                 ~now:now_before
                 ~today:today_before
                 ~gen:gen_before
                 ~base_dir
                 ~db_path
                 ~wal_path
                 ~shm_path
                 ~continuity_dir
                 entry.crs_stamps ->
          Some { entry.crs_summary with Summary.generated_at = Masc_domain.now_iso () }
        | Some _ | None -> None
      in
      (match cached with
       | Some summary -> Ok summary
       | None ->
         let root_before = observe_dir base_dir in
         (match Keeper_tool_call_log.read_recent ~n () with
          | Error (Keeper_tool_call_log.Index_unavailable _ as error) ->
            Stdlib.Mutex.protect recent_summary_mu (fun () ->
              Hashtbl.remove recent_summary_cache key);
            Error error
          | Ok records ->
            let summary = summarize ~sampling:(Recent_n n) records in
            let now_after = Unix.gettimeofday () in
            let gen_after = Atomic.get log_write_generation in
            let to_store =
              if gen_before <> gen_after then None
              else
                match
                  capture_recent_stamps
                    ~now_before
                    ~now_after
                    ~today_before
                    ~gen:gen_after
                    ~base_dir
                    ~root_before
                    ~db_path
                    ~wal_path
                    ~shm_path
                    ~continuity_dir
                with
                | Some crs_stamps -> Some { crs_stamps; crs_summary = summary }
                | None -> None
            in
            Stdlib.Mutex.protect recent_summary_mu (fun () ->
              match to_store with
              | None -> Hashtbl.remove recent_summary_cache key
              | Some entry ->
                if not (Hashtbl.mem recent_summary_cache key)
                   && Hashtbl.length recent_summary_cache >= recent_summary_cache_max
                then Hashtbl.clear recent_summary_cache;
                Hashtbl.replace recent_summary_cache key entry);
            Ok summary))

let aggregate_summary sampling
  : (Summary.t, Keeper_tool_call_log.index_error) result =
  match sampling with
  | Window_hours hours -> aggregate_window_hours hours
  | Recent_n n -> aggregate_recent_n n
;;

let aggregate sampling : (Yojson.Safe.t, Keeper_tool_call_log.index_error) result =
  Result.map summary_to_json (aggregate_summary sampling)
;;
