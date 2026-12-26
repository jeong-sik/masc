(** Activity_graph — event storage. *)

include Activity_graph_types

type write_observer = { callback : base_path:string -> unit }
let write_observers : write_observer list Atomic.t = Atomic.make []
let write_notification_failures = Atomic.make 0
let failed_write_notifications () = Atomic.get write_notification_failures

let rec update_write_observers change =
  let before = Atomic.get write_observers in
  if not (Atomic.compare_and_set write_observers before (change before)) then
    update_write_observers change
;;

let subscribe_written callback =
  let observer = { callback } in
  update_write_observers (fun before -> observer :: before);
  fun () -> update_write_observers (List.filter (fun current -> current != observer))
;;

let notify_written ~base_path =
  List.iter (fun observer ->
    match observer.callback ~base_path with
    | () -> ()
    | exception _ ->
        (* cancel-guard-ok: a metadata listener cannot replace the write's
           outcome, including cancellation. No I/O runs at this boundary. *)
        ignore (Atomic.fetch_and_add write_notification_failures 1))
    (Atomic.get write_observers)
;;

(* ================================================================ *)
(* File storage paths                                               *)
(* ================================================================ *)

let location (config : Workspace_utils.config) =
  Dated_jsonl.Store.at
    (Workspace_utils.dated_store_root config)
    Dated_jsonl.Store.Root.Activity_events

let root_dir (config : Workspace_utils.config) = Dated_jsonl.Store.dir (location config)

let day_path (config : Workspace_utils.config) =
  (Dated_jsonl.Store.dated_path_now (location config)).Dated_jsonl.Store.path

let seq_path (config : Workspace_utils.config) =
  Filename.concat (root_dir config) Common.activity_sequence_filename

let lock_path (config : Workspace_utils.config) =
  Filename.concat (root_dir config) Common.activity_lock_name

(* A lock on the store's own sidecar, not the workspace's lease: a lease is a
   file made and removed again for each holder, in some twenty file calls. *)
let with_store_lock config f =
  Workspace_utils.mkdir_p (root_dir config);
  File_lock_eio.with_lock (lock_path config) f

let write_current_seq config seq =
  match Fs_compat.save_file_atomic_strict (seq_path config) (string_of_int seq) with
  | Ok () -> ()
  | Error msg -> raise (Sys_error msg)

let append_line path line =
  Fs_compat.append_lines path line

let sanitize_entity_ref (value : entity_ref) =
  {
    kind = Safe_ops.sanitize_text_utf8 value.kind;
    id = Safe_ops.sanitize_text_utf8 value.id;
  }

let sanitize_event (value : event) =
  {
    value with
    ts_iso = Safe_ops.sanitize_text_utf8 value.ts_iso;
    kind = Safe_ops.sanitize_text_utf8 value.kind;
    actor = Option.map sanitize_entity_ref value.actor;
    subject = Option.map sanitize_entity_ref value.subject;
    payload = Safe_ops.sanitize_json_utf8 value.payload;
    tags = List.map Safe_ops.sanitize_text_utf8 value.tags;
  }

(* Trace the upstream emitter when sanitize_event repairs invalid UTF-8
   or replaces disallowed control characters. Compare physical equality (==)
   to detect whether sanitization changed any bytes.  sanitize_text_utf8
   and sanitize_json_utf8 both return the original object unchanged when
   no repair is needed, so == is a reliable O(1) change detector for
   string and json values.
   Note: entity_ref is a record and Option.map / List.map always allocate
   new wrappers, so actor/subject/tags are compared field-by-field.
   This surfaces "which kind of event / actor needed text repair at the emit
   site" without requiring post-hoc forensics on the read-path repair log.
   Log fires once per (kind × actor) via a new call since the Warn channel
   has no built-in dedup; operators should correlate with the Otel_metric_store
   repair counter for frequency. *)
let sanitize_event_traced (value : event) : event =
  let sanitized = sanitize_event value in
  (* entity_ref fields: both sanitize_text_utf8 calls return the original
     string when no repair is needed. *)
  let entity_ref_changed (sa : entity_ref option) (oa : entity_ref option) =
    match sa, oa with
    | None, None -> false
    | Some sa', Some oa' ->
        not (sa'.kind == oa'.kind) || not (sa'.id == oa'.id)
    | _ -> true
  in
  (* Fast change detection via physical equality — sanitize_text_utf8 and
     sanitize_json_utf8 return the original object when no repair is done.
     List.map always allocates a new list, so tags are compared element-wise. *)
  let changed =
    not (sanitized.ts_iso == value.ts_iso)
    || not (sanitized.kind == value.kind)
    || entity_ref_changed sanitized.actor value.actor
    || entity_ref_changed sanitized.subject value.subject
    || not (sanitized.payload == value.payload)
    (* tags: List.map preserves length, so exists2 is safe here.  We still
       handle the length-mismatch case explicitly (returns "changed") in
       case sanitize_event is ever modified to filter items. *)
    || (let n = List.length value.tags in
        if List.length sanitized.tags <> n then true
        else
          List.exists2 (fun st ot -> not (st == ot)) sanitized.tags value.tags)
  in
  if changed then begin
    let actor_str = match value.actor with
      | Some a -> a.id
      | None -> "<none>"
    in
    Log.Misc.warn
      "[activity_graph] text repaired at emit kind=%s actor=%s \
       — upstream text contained invalid UTF-8 or disallowed control characters; trace the caller that \
       constructs payloads for this (kind, actor) pair"
      value.kind actor_str
  end;
  sanitized

(* ================================================================ *)
(* Event reading                                                    *)
(* ================================================================ *)

type newest =
  { events : event list
  ; unreadable_rows : int
  }

let event_of_row = function
  | Dated_jsonl.Parsed json -> event_of_yojson json
  | Dated_jsonl.Malformed_json _ -> None

(* The store grows by tens of MB a day, so a read starts at the last row and
   ends as soon as it has its answer. *)
let newest config ?since ~limit ~keep () =
  if limit <= 0
  then Ok { events = []; unreadable_rows = 0 }
  else (
    let events = ref [] in
    let kept = ref 0 in
    let unreadable_rows = ref 0 in
    let is_before_since (event : event) =
      match since with
      | None -> false
      | Some since -> float_of_int event.ts_ms < since *. 1000.0
    in
    let visit row =
      match event_of_row row with
      | None ->
        incr unreadable_rows;
        None
      | Some event when is_before_since event -> Some ()
      | Some event ->
        if keep event
        then (
          events := event :: !events;
          incr kept);
        if !kept = limit then Some () else None
    in
    Dated_jsonl.find_latest_entry_result (Dated_jsonl.open_store (location config)) visit
    |> Result.map (fun (_ : unit option) ->
      { events = !events; unreadable_rows = !unreadable_rows }))
;;

(* ================================================================ *)
(* Event emission                                                   *)
(* ================================================================ *)

(* The number of the next event. A counter that is gone or holds no number is
   read back from the rows: starting at 1 would sort every new event below the
   stored ones. A counter that is there and does not read raises, so nothing is
   saved over it. *)
let next_seq config =
  let saved =
    Option.bind
      (Fs_compat.load_file_opt (seq_path config))
      (fun raw -> int_of_string_opt (String.trim raw))
  in
  match saved with
  | Some seq -> seq + 1
  | None ->
    let found = function
      | Ok value -> value
      | Error error -> raise (Sys_error (Dated_jsonl.read_error_to_string error))
    in
    let last_seq path =
      found
        (Dated_jsonl.find_latest_entry_in_file_result path (fun row ->
           Option.map (fun (event : event) -> event.seq) (event_of_row row)))
    in
    (* The newest file that holds a row, and the one before it: a clock that
       moved back appends to an older file. *)
    Dated_jsonl.open_store (location config)
    |> Dated_jsonl.month_dir_paths_newest_first_result
    |> found
    |> List.to_seq
    |> Seq.concat_map (fun month ->
      List.to_seq (found (Dated_jsonl.day_file_paths_newest_first_result month)))
    |> Seq.filter_map last_seq
    |> Seq.take 2
    |> Seq.fold_left max 0
    |> succ
;;

let emit (config : Workspace_utils.config) ?actor ?subject ?(tags = []) ~kind ~payload () =
  Fun.protect ~finally:(fun () -> notify_written ~base_path:config.base_path)
    (fun () ->
    (* The lock, the counter and the line are one job on a system thread. Each
       job waits its turn, and a Keeper's tool call waits for its event. *)
    Eio_guard.run_in_systhread ~label:"activity-event-append" (fun () ->
      with_store_lock config (fun () ->
        (* The directory made and the file opened come from one reading of the
           clock. *)
        let day_file = day_path config in
        Workspace_utils.mkdir_p (Filename.dirname day_file);
        let seq = next_seq config in
        write_current_seq config seq;
        let value =
          {
            seq;
            ts_ms = now_ts_ms ();
            ts_iso = Masc_domain.now_iso ();
            kind;
            actor;
            subject;
            payload;
            tags;
          }
          |> sanitize_event_traced
        in
        append_line day_file (Yojson.Safe.to_string (event_to_yojson value) ^ "\n");
        value)))
