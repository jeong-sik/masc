(** Keeper_gate_tool_events — aggregates tool rejection counts and
    approval queue depth/latency for operator visibility.

    Two data sources:
    1. In-memory ring of recent tool-skip events recorded via
       [record_tool_skipped], registered at module initialisation as the
       [Keeper_keepalive_signal.record_tool_skipped] callback so the ring
       carries the same (tool_name, reason_code) the SSE stream emits. The
       ring gives operators a "last N minutes" view without tailing JSONL.
    2. Live approval queue state returned by
       [Keeper_approval_queue.list_pending_entries_for_workspace]. Approval queue metrics
       are computed from the current pending set; this module does not parse
       the approval audit JSONL.

    Window for tool-rejection counts is configurable per-request via the
    GraphQL [Query.gateToolEvents(windowMinutes:)] argument.

    @since #6810 follow-up — observability gap #1 + #6 *)

(* ── Tool rejection ring ─────────────────────────────────── *)

(** Single recorded rejection event. *)
type rejection_event = {
  ts : float;
  keeper_name : string option;
  tool_name : string;
  reason_code : string;
}
let max_ring_size = 43200
(** Bounded ring buffer to prevent unbounded memory growth.
    43200 events at ~1 skip/sec sustained covers 12 hours, matching
    the largest dashboard window (720m). *)

let ring_mu = Stdlib.Mutex.create ()

(* Fixed-capacity circular buffer so every append is O(1) with zero
   per-event list copying, even at full capacity (43,200 events). *)
type rejection_ring = {
  slots : rejection_event option array;
  mutable head : int;
  mutable count : int;
}

let ring : rejection_ring =
  { slots = Array.make max_ring_size None; head = 0; count = 0 }

let record_failure_callback_label =
  "dashboard_gate_tool_skipped_record"

let record_tool_skipped_failure exn =
  Otel_metric_store.inc_counter
    Keeper_metrics.(to_string LifecycleCallbackFailures)
    ~labels:[ ("callback", record_failure_callback_label) ]
    ();
  Log.Dashboard.warn
    "dashboard Gate metrics failed to record tool skip: %s"
    (Printexc.to_string exn)

let append_rejection_event event =
  Stdlib.Mutex.protect ring_mu (fun () ->
    ring.slots.(ring.head) <- Some event;
    ring.head <- (ring.head + 1) mod max_ring_size;
    if ring.count < max_ring_size then ring.count <- ring.count + 1)

let record_tool_skipped_with_append ~append ~keeper_name ~tool_name ~reason_code =
  (* NDT-OK: observation boundary. The ring stamps when the skip was seen; no
     branch reads [ts] back, only the window filter in the projection does. *)
  let event = { ts = Unix.gettimeofday (); keeper_name; tool_name; reason_code } in
  try
    append event
  with
  | Eio.Cancel.Cancelled _ as e -> raise e
  | exn -> record_tool_skipped_failure exn

(** Record a tool-skip event. Installed as the
    [Keeper_keepalive_signal.record_tool_skipped] callback so the in-memory
    ring stays in sync with the SSE event stream. *)
let record_tool_skipped ~tool_name ~reason_code =
  record_tool_skipped_with_append
    ~append:append_rejection_event
    ~keeper_name:None
    ~tool_name
    ~reason_code

let record_tool_skipped_for_keeper ~keeper_name ~tool_name ~reason_code =
  record_tool_skipped_with_append
    ~append:append_rejection_event
    ~keeper_name:(Some keeper_name)
    ~tool_name
    ~reason_code

(** Reset the ring. Test-only helper — exposed because the alcotest cases
    need to start from a clean state regardless of test order. *)
let reset_for_testing () =
  Stdlib.Mutex.protect ring_mu (fun () ->
    Array.fill ring.slots 0 max_ring_size None;
    ring.head <- 0;
    ring.count <- 0)

let snapshot_ring () =
  Stdlib.Mutex.protect ring_mu (fun () ->
    let rec collect i acc =
      if i >= ring.count then List.rev acc
      else
        let idx = (ring.head - 1 - i + max_ring_size) mod max_ring_size in
        match ring.slots.(idx) with
        | Some ev -> collect (i + 1) (ev :: acc)
        | None -> collect (i + 1) acc
    in
    collect 0 [])

let inject_for_testing ~tool_name ~reason_code ~ts =
  let event = { ts; keeper_name = None; tool_name; reason_code } in
  append_rejection_event event

let inject_with_keeper_for_testing ~keeper_name ~tool_name ~reason_code ~ts =
  let event = { ts; keeper_name = Some keeper_name; tool_name; reason_code } in
  append_rejection_event event

let max_ring_size_for_testing = max_ring_size

let ring_size_for_testing () =
  Stdlib.Mutex.protect ring_mu (fun () -> ring.count)

let record_tool_skipped_with_append_for_testing ~append ~tool_name ~reason_code =
  record_tool_skipped_with_append
    ~append:(fun _event -> append ())
    ~keeper_name:None
    ~tool_name
    ~reason_code

(** Aggregate [(tool_name, reason_code) -> count] over the supplied window.
    [now_ts] is injectable for testing.  Returns a deterministic ordering:
    count desc, then tool_name asc, then reason_code asc. *)
let tool_rejection_counts
    ?(reads_keeper = Fun.const true)
    ?(include_unattributed = true)
    ~now_ts
    ~window_minutes
    () :
    (string * string * int) list =
  let since = now_ts -. (float_of_int window_minutes *. 60.0) in
  let visible_event ev =
    match ev.keeper_name with
    | Some keeper -> reads_keeper keeper
    | None -> include_unattributed
  in
  let module SMap = Map.Make (struct
    type t = string * string
    let compare = compare
  end) in
  let counts =
    List.fold_left
      (fun acc ev ->
        if ev.ts >= since && visible_event ev
        then
          let key = (ev.tool_name, ev.reason_code) in
          let prior = Option.value (SMap.find_opt key acc) ~default:0 in
          SMap.add key (prior + 1) acc
        else acc)
      SMap.empty (snapshot_ring ())
  in
  SMap.bindings counts
  |> List.map (fun ((tool, reason), count) -> (tool, reason, count))
  |> List.sort (fun (t1, r1, c1) (t2, r2, c2) ->
      let by_count = Int.compare c2 c1 in
      if by_count <> 0 then by_count
      else
        let by_tool = String.compare t1 t2 in
        if by_tool <> 0 then by_tool
        else String.compare r1 r2)

(* ── Approval queue depth & latency ─────────────────────── *)

(** Approval queue snapshot: depth + wait-time percentiles. *)
type approval_summary = {
  depth : int;
  p50_wait_sec : float option;
  p95_wait_sec : float option;
  oldest_pending_sec : float option;
}

let approval_queue_summary_of_entries ~now_ts entries : approval_summary =
  let depth = List.length entries in
  let waits = Measured_samples.create ~capacity:depth () in
  List.iter
    (fun (entry : Keeper_approval_queue_rules_types.pending_approval) ->
      Measured_samples.add waits (Float.max 0.0 (now_ts -. entry.requested_at)))
    entries;
  match Measured_samples.summary_in_place Linear ~tail:P95 waits with
  | None ->
    { depth; p50_wait_sec = None; p95_wait_sec = None;
      oldest_pending_sec = None }
  | Some { median; tail; maximum } ->
    {
      depth;
      p50_wait_sec = Some median;
      p95_wait_sec = Some tail;
      oldest_pending_sec = Some maximum;
    }

(* ── Projection ──────────────────────────────────────────── *)

let tool_rejections_top_n = 20

type t = {
  generated_at : float;
  window_minutes : int;
  tool_rejections : (string * string * int) list;
  approval_queue :
    (approval_summary, Keeper_approval_queue_result.storage_error) result;
}

let of_pending_result
    ?(reads_keeper = Fun.const true)
    ?(include_unattributed = true)
    ~now_ts
    ~window_minutes
    pending_result =
  { generated_at = now_ts
  ; window_minutes
  ; tool_rejections =
      tool_rejection_counts ~reads_keeper ~include_unattributed
        ~now_ts ~window_minutes ()
      |> List.filteri (fun i _ -> i < tool_rejections_top_n)
  ; approval_queue =
      Result.map
        (fun entries ->
          entries
          |> List.filter
               (fun (entry : Keeper_approval_queue_rules_types.pending_approval) ->
                 reads_keeper entry.keeper_name)
          |> approval_queue_summary_of_entries ~now_ts)
        pending_result
  }

(** Top-level read. *)
let read
    ?(reads_keeper = Fun.const true)
    ?(include_unattributed = true)
    ~base_path
    ~window_minutes
    () : t =
  (* NDT-OK: GraphQL observation boundary; captured once for the pure projection. *)
  let now_ts = Unix.gettimeofday () in
  of_pending_result
    ~reads_keeper
    ~include_unattributed
    ~now_ts
    ~window_minutes
    (Keeper_approval_queue.list_pending_entries_for_workspace ~base_path)

let of_pending_result_for_testing = of_pending_result

let () = Keeper_keepalive_signal.register_record_tool_skipped record_tool_skipped
