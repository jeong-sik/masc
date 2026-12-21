type durations =
  { samples : int
  ; p50_s : float
  ; p90_s : float
  }

type after_rejection =
  { resubmitted : int
  ; released : int
  ; cancelled : int
  ; completed : int
  ; unanswered : int
  }

type t =
  { window_start : float
  ; window_end : float
  ; approved : int
  ; rejected : int
  ; submit_to_verdict : durations option
  ; verdicts_without_submission : int
  ; rejection_to_next_move : durations option
  ; rejection_to_resubmission : durations option
  ; after_rejection : after_rejection
  }

module Times = Measured_samples

let durations_of times =
  match Times.summary_in_place Nearest_rank ~tail:P90 times with
  | None -> None
  | Some s -> Some { samples = Times.length times; p50_s = s.median; p90_s = s.tail }
;;

let recorded_at = function
  | Workspace_task_loop_event.Transition { at; _ } | Verdict { at; _ } -> at
;;

(* Preserve input order at equal timestamps. The log normally arrives in
   order, so check that invariant before sorting. The array is private and
   stays immutable after preparation, including when windows share it. *)
let timeline events =
  let usable event = Float.is_finite (recorded_at event) in
  let valid = if List.for_all usable events then events else List.filter usable events in
  let rows = Array.of_list valid in
  let rec ordered i =
    i >= Array.length rows
    || (recorded_at rows.(i - 1) <= recorded_at rows.(i) && ordered (i + 1))
  in
  if not (ordered 1) then
    Array.stable_sort (fun a b -> Float.compare (recorded_at a) (recorded_at b)) rows;
  rows
;;

type bounds = { first : int; stop : int }

(* A window includes both endpoint times. It is completely identified on a
   given timeline by two cuts, including when several events share a time. *)
let bounds events ~window_start ~window_end =
  let cut before =
    let rec search lo hi =
      if lo = hi then lo
      else
        let middle = lo + ((hi - lo) / 2) in
        if before (recorded_at events.(middle))
        then search (middle + 1) hi
        else search lo middle
    in
    search 0 (Array.length events)
  in
  { first = cut (fun at -> at < window_start)
  ; stop = cut (fun at -> at <= window_end)
  }
;;

(* A submission consumes a pending rejection. A verdict consumes a
   pending submission. Only rejections in the window need following. *)
type pending = Submitted_at of float | Rejected_at of float

let measure ~window_start ~window_end events { first; stop } =
  let pending : (string, pending) Hashtbl.t = Hashtbl.create 0 in
  let approved = ref 0
  and rejected = ref 0
  and verdicts_without_submission = ref 0
  and resubmitted = ref 0
  and released = ref 0
  and cancelled = ref 0
  and completed = ref 0 in
  let submit_to_verdict = Times.create ()
  and rejection_to_next_move = Times.create ()
  and rejection_to_resubmission = Times.create () in
  let on_transition task_id at (status : Masc_domain.Task_status_tag.t) =
    let on_move count =
      match Hashtbl.find_opt pending task_id with
      | Some (Rejected_at rejected_at) ->
        incr count;
        Hashtbl.remove pending task_id;
        (match Times.of_float (at -. rejected_at) with
         | None -> ()
         | Some elapsed ->
           Times.add_measured rejection_to_next_move elapsed;
           if status = Awaiting_verification
           then Times.add_measured rejection_to_resubmission elapsed)
      | None | Some (Submitted_at _) -> ()
    in
    match status with
    | Awaiting_verification ->
      on_move resubmitted;
      Hashtbl.replace pending task_id (Submitted_at at)
    | Todo -> on_move released
    | Cancelled -> on_move cancelled
    | Done -> on_move completed
    | Claimed | In_progress -> ()
  in
  (* Walk the prefix too. An earlier submission may explain an in-window
     verdict, but a later move cannot answer a rejection in this window. *)
  for i = 0 to stop - 1 do
    match events.(i) with
    | Workspace_task_loop_event.Transition { task_id; at; to_status; from_status = _ } ->
      on_transition task_id at to_status
    | Workspace_task_loop_event.Verdict { task_id; at; verdict } ->
      if i < first then Hashtbl.remove pending task_id
      else (
        (match Hashtbl.find_opt pending task_id with
         | Some (Submitted_at start) -> Times.add submit_to_verdict (at -. start)
         | None | Some (Rejected_at _) -> incr verdicts_without_submission);
        match verdict with
        | Approved ->
          incr approved;
          Hashtbl.remove pending task_id
        | Rejected ->
          incr rejected;
          Hashtbl.replace pending task_id (Rejected_at at))
  done;
  let unanswered =
    Hashtbl.fold
      (fun _ state count ->
        match state with Rejected_at _ -> count + 1 | Submitted_at _ -> count)
      pending 0
  in
  { window_start
  ; window_end
  ; approved = !approved
  ; rejected = !rejected
  ; submit_to_verdict = durations_of submit_to_verdict
  ; verdicts_without_submission = !verdicts_without_submission
  ; rejection_to_next_move = durations_of rejection_to_next_move
  ; rejection_to_resubmission = durations_of rejection_to_resubmission
  ; after_rejection =
      { resubmitted = !resubmitted
      ; released = !released
      ; cancelled = !cancelled
      ; completed = !completed
      ; unanswered
      }
  }
;;

let of_events ~window_start ~window_end events =
  let events = timeline events in
  measure ~window_start ~window_end events (bounds events ~window_start ~window_end)
;;

let durations_json = function
  | None -> `Null
  | Some { samples; p50_s; p90_s } ->
    `Assoc [ "samples", `Int samples; "p50_s", `Float p50_s; "p90_s", `Float p90_s ]
;;

let to_json loop =
  `Assoc
    [ "window_start", `String (Masc_domain.iso8601_of_unix_seconds loop.window_start)
    ; "window_end", `String (Masc_domain.iso8601_of_unix_seconds loop.window_end)
    ; "approved", `Int loop.approved
    ; "rejected", `Int loop.rejected
    ; "submit_to_verdict", durations_json loop.submit_to_verdict
    ; "verdicts_without_submission", `Int loop.verdicts_without_submission
    ; "rejection_to_next_move", durations_json loop.rejection_to_next_move
    ; "rejection_to_resubmission", durations_json loop.rejection_to_resubmission
    ; ( "after_rejection"
      , `Assoc
          [ "resubmitted", `Int loop.after_rejection.resubmitted
          ; "released", `Int loop.after_rejection.released
          ; "cancelled", `Int loop.after_rejection.cancelled
          ; "completed", `Int loop.after_rejection.completed
          ; "unanswered", `Int loop.after_rejection.unanswered
          ] )
    ]
;;

type reading =
  { loop : t
  ; unreadable_rows : int
  }

type day_loop_data =
  { events_rev : Workspace_task_loop_event.t list
  ; unreadable_rows : int
  }

let empty_day_data = { events_rev = []; unreadable_rows = 0 }

let fold_day_entry data = function
  | Dated_jsonl.Parsed row ->
    (match Workspace_task_loop_event.of_json row with
     | Workspace_task_loop_event.Event event ->
       { data with events_rev = event :: data.events_rev }
     | Workspace_task_loop_event.Unreadable_loop_row ->
       { data with unreadable_rows = data.unreadable_rows + 1 }
     | Workspace_task_loop_event.Not_a_loop_row -> data)
  | Dated_jsonl.Malformed_json _ ->
    { data with unreadable_rows = data.unreadable_rows + 1 }
;;

let collect_kept_data kept =
  let chunks_rev, unreadable_rows =
    Dated_jsonl_kept_days.fold kept ~init:([], 0) ~f:(fun (chunks, unreadable) _day data ->
      data.events_rev :: chunks, unreadable + data.unreadable_rows)
  in
  timeline (List.fold_left (fun acc rows -> List.rev_append rows acc) [] chunks_rev),
  unreadable_rows
;;

module Days = Dated_jsonl_kept_days

type cached_store =
  { kept : day_loop_data Days.t
  ; events : Workspace_task_loop_event.t array
  ; bounds : bounds
  ; reading : reading
  }

(* The lifetime of a workspace key bounds the lifetime of its projection.
   Only the lookup and compare-and-publish take the lock. A slower reader
   cannot overwrite a result another reader has already published. *)
module Cache = struct
  module Table = Ephemeron.K1.Make (String)
  let entries : cached_store Table.t = Table.create 0
  let mutex = Stdlib.Mutex.create ()

  let find key = Stdlib.Mutex.protect mutex (fun () -> Table.find_opt entries key)

  let publish key ~expected next =
    Stdlib.Mutex.protect mutex (fun () ->
      let matches =
        match expected, Table.find_opt entries key with
        | None, None -> true
        | Some a, Some b -> a == b
        | Some _, None | None, Some _ -> false
      in
      if matches then
        match next with
        | Some entry -> Table.replace entries key entry
        | None -> Table.remove entries key)
  ;;
end

(* An incomplete trailing row has no committed append cursor. The ordinary
   reader can still report the row as malformed. Never retain that reading. *)
let read_uncached store ~since ~until ~window_start ~window_end =
  let data = ref empty_day_data in
  let open Result.Syntax in
  let* () =
    Dated_jsonl.iter_committed_range_entries_result store ~since ~until
      (fun row -> data := fold_day_entry !data row)
  in
  Ok
    { loop = of_events ~window_start ~window_end (List.rev !data.events_rev)
    ; unreadable_rows = !data.unreadable_rows
    }
;;

let read_window config ~window_start ~window_end ~since ~until =
  (* Closing this name-only handle would drop today's shared append writer. *)
  let store =
    Dated_jsonl.open_store
      (Dated_jsonl.Store.at (Workspace.dated_store_root config) Dated_jsonl.Store.Root.Events)
  in
  let key = config.Workspace.base_path in
  let prior = Cache.find key in
  let previous = match prior with None -> Days.empty | Some c -> c.kept in
  let days = Days.days_between ~since:window_start ~until:window_end in
  match Days.refresh store ~days ~init:empty_day_data ~f:fold_day_entry previous with
  | Error error ->
    Cache.publish key ~expected:prior None;
    if Dated_jsonl.needs_fresh_window error then
      read_uncached store ~since ~until ~window_start ~window_end
    else Error error
  | Ok kept ->
    let project events unreadable_rows bounds =
      let loop = measure ~window_start ~window_end events bounds in
      let reading = { loop; unreadable_rows } in
      Cache.publish key ~expected:prior (Some { kept; events; bounds; reading });
      Ok reading
    in
    match prior with
    | Some cached when cached.kept == kept ->
      let current = bounds cached.events ~window_start ~window_end in
      if current = cached.bounds then
        let reading = cached.reading in
        Ok { reading with loop = { reading.loop with window_start; window_end } }
      else project cached.events cached.reading.unreadable_rows current
    | None | Some _ ->
      let events, unreadable_rows = collect_kept_data kept in
      project events unreadable_rows (bounds events ~window_start ~window_end)
;;

let read config ~window_start ~window_end =
  let invalid () =
    Error
      (Dated_jsonl.Invalid_date_range
         { since = Float.to_string window_start; until = Float.to_string window_end })
  in
  if not (Float.is_finite window_start && Float.is_finite window_end)
     || window_start > window_end
  then invalid ()
  else
    match Jsonl_writer.day_key ~ts:window_start, Jsonl_writer.day_key ~ts:window_end with
    | exception Unix.Unix_error _ -> invalid ()
    | since, until ->
      if Option.is_none (Dated_jsonl.Layout.parse_date since)
         || Option.is_none (Dated_jsonl.Layout.parse_date until)
      then Error (Dated_jsonl.Invalid_date_range { since; until })
      else read_window config ~window_start ~window_end ~since ~until
;;
