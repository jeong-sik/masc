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

let median_percent = 50
let tail_percent = 90
let percent_scale = 100

(* Nearest rank: the smallest sample with at least [percent] of the samples at
   or below it. [sorted] is ascending and not empty. *)
let nearest_rank ~percent sorted =
  let count = Array.length sorted in
  let rank = ((percent * count) + percent_scale - 1) / percent_scale in
  sorted.(Int.max 0 (rank - 1))
;;

let durations_of = function
  | [] -> None
  | samples ->
    let sorted = Array.of_list samples in
    Array.sort Float.compare sorted;
    Some
      { samples = Array.length sorted
      ; p50_s = nearest_rank ~percent:median_percent sorted
      ; p90_s = nearest_rank ~percent:tail_percent sorted
      }
;;

let recorded_at = function
  | Workspace_task_loop_event.Transition { at; _ } | Verdict { at; _ } -> at
;;

(* What the events have said so far about one Task. *)
type task_state =
  { submitted_at : float option  (** A submission no verdict has answered yet. *)
  ; rejected_at : float option  (** A rejection its Task has not moved on from. *)
  }

let no_state = { submitted_at = None; rejected_at = None }

(* The move a transition makes after a rejection. A rejected Task is in
   progress again; a transition that leaves it in progress or claimed is not a
   move away from the rejection. *)
type move =
  | Resubmitted
  | Released
  | Cancelled_after
  | Completed
  | Not_a_move

let move_of_status : Masc_domain.Task_status_tag.t -> move = function
  | Awaiting_verification -> Resubmitted
  | Todo -> Released
  | Cancelled -> Cancelled_after
  | Done -> Completed
  | Claimed | In_progress -> Not_a_move
;;

let of_events ~window_start ~window_end events =
  let in_window at = Float.compare at window_start >= 0 && Float.compare at window_end <= 0 in
  let states : (string, task_state) Hashtbl.t = Hashtbl.create 256 in
  let state_of task_id = Option.value ~default:no_state (Hashtbl.find_opt states task_id) in
  let approved = ref 0
  and rejected = ref 0
  and verdicts_without_submission = ref 0
  and resubmitted = ref 0
  and released = ref 0
  and cancelled = ref 0
  and completed = ref 0 in
  let submit_to_verdict = ref []
  and rejection_to_next_move = ref []
  and rejection_to_resubmission = ref [] in
  let on_event = function
    | Workspace_task_loop_event.Transition { task_id; at; to_status; from_status = _ } ->
      let state = state_of task_id in
      let move = move_of_status to_status in
      let rejected_at =
        match state.rejected_at, move with
        | None, (Resubmitted | Released | Cancelled_after | Completed | Not_a_move) -> None
        | Some _ as still_open, Not_a_move -> still_open
        | Some rejected_at, ((Resubmitted | Released | Cancelled_after | Completed) as moved) ->
          if in_window rejected_at
          then (
            let waited = at -. rejected_at in
            rejection_to_next_move := waited :: !rejection_to_next_move;
            match moved with
            | Resubmitted ->
              incr resubmitted;
              rejection_to_resubmission := waited :: !rejection_to_resubmission
            | Released -> incr released
            | Cancelled_after -> incr cancelled
            | Completed -> incr completed
            | Not_a_move -> ());
          None
      in
      let submitted_at =
        match move with
        | Resubmitted -> Some at
        | Released | Cancelled_after | Completed | Not_a_move -> state.submitted_at
      in
      Hashtbl.replace states task_id { submitted_at; rejected_at }
    | Workspace_task_loop_event.Verdict { task_id; at; verdict } ->
      let state = state_of task_id in
      if in_window at
      then (
        (match verdict with
         | Approved -> incr approved
         | Rejected -> incr rejected);
        match state.submitted_at with
        | Some submitted_at -> submit_to_verdict := (at -. submitted_at) :: !submit_to_verdict
        | None -> incr verdicts_without_submission);
      let rejected_at =
        match verdict with
        | Approved -> None
        | Rejected -> Some at
      in
      Hashtbl.replace states task_id { submitted_at = None; rejected_at }
  in
  (* What was recorded after the window's end is not this window's: a day
     file holds the rest of its day, and a move made then would otherwise
     answer a rejection the window ended with. *)
  let by_window_end event = Float.compare (recorded_at event) window_end <= 0 in
  List.iter
    on_event
    (List.stable_sort
       (fun a b -> Float.compare (recorded_at a) (recorded_at b))
       (List.filter by_window_end events));
  let unanswered =
    Hashtbl.fold
      (fun _ state count ->
         match state.rejected_at with
         | Some rejected_at when in_window rejected_at -> count + 1
         | Some _ | None -> count)
      states
      0
  in
  { window_start
  ; window_end
  ; approved = !approved
  ; rejected = !rejected
  ; submit_to_verdict = durations_of !submit_to_verdict
  ; verdicts_without_submission = !verdicts_without_submission
  ; rejection_to_next_move = durations_of !rejection_to_next_move
  ; rejection_to_resubmission = durations_of !rejection_to_resubmission
  ; after_rejection =
      { resubmitted = !resubmitted
      ; released = !released
      ; cancelled = !cancelled
      ; completed = !completed
      ; unanswered
      }
  }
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

let read config ~window_start ~window_end =
  (* The handle only names where the store is. It is not closed:
     [Dated_jsonl.close] drops the shared append writer of today's file, which
     belongs to whoever is writing the log. *)
  let store =
    Dated_jsonl.open_store
      (Dated_jsonl.Store.at (Workspace.dated_store_root config) Dated_jsonl.Store.Root.Events)
  in
  let events = ref [] in
  let unreadable_rows = ref 0 in
  let read =
    Dated_jsonl.iter_range_entries_result
      store
      ~since:(Jsonl_writer.day_key ~ts:window_start)
      ~until:(Jsonl_writer.day_key ~ts:window_end)
      (function
        | Dated_jsonl.Parsed row ->
          (match Workspace_task_loop_event.of_json row with
           | Event event -> events := event :: !events
           | Unreadable_loop_row -> incr unreadable_rows
           | Not_a_loop_row -> ())
        | Dated_jsonl.Malformed_json _ -> incr unreadable_rows)
  in
  (* Rows were collected newest first. The log's own order is handed on: it
     is what orders two rows stamped with the same second. *)
  Result.map
    (fun () ->
       { loop = of_events ~window_start ~window_end (List.rev !events)
       ; unreadable_rows = !unreadable_rows
       })
    read
;;
