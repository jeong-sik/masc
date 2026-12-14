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

let settle_window_s = 0.05

let is_settled ~now ~mtime ~ctime =
  now -. mtime >= settle_window_s && now -. ctime >= settle_window_s
;;

let observe_dir path =
  match Unix.lstat path with
  | { Unix.st_kind = Unix.S_DIR
    ; st_dev
    ; st_ino
    ; st_mtime
    ; st_ctime
    ; st_perm
    ; st_uid
    ; st_gid
    ; _
    } ->
    Dir_present
      { ds_dev = st_dev
      ; ds_ino = st_ino
      ; ds_mtime = st_mtime
      ; ds_ctime = st_ctime
      ; ds_perm = st_perm
      ; ds_uid = st_uid
      ; ds_gid = st_gid
      }
  | { Unix.st_kind =
        Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK
    ; _
    } -> Dir_unusable
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Dir_missing
  | exception Unix.Unix_error _ -> Dir_unusable
;;

let dir_stamp_equal (a : dir_stamp) (b : dir_stamp) =
  a.ds_dev = b.ds_dev
  && a.ds_ino = b.ds_ino
  && Float.equal a.ds_mtime b.ds_mtime
  && Float.equal a.ds_ctime b.ds_ctime
  && a.ds_perm = b.ds_perm
  && a.ds_uid = b.ds_uid
  && a.ds_gid = b.ds_gid
;;

let dir_obs_settled_equal ~now a b =
  match a, b with
  | Dir_missing, Dir_missing -> true
  | Dir_present sa, Dir_present sb ->
    dir_stamp_equal sa sb && is_settled ~now ~mtime:sb.ds_mtime ~ctime:sb.ds_ctime
  | Dir_unusable, (Dir_missing | Dir_present _ | Dir_unusable)
  | (Dir_missing | Dir_present _), Dir_unusable
  | Dir_missing, Dir_present _
  | Dir_present _, Dir_missing -> false
;;

let lstat_regular_file path =
  match Unix.lstat path with
  | { Unix.st_kind = Unix.S_REG
    ; st_dev
    ; st_ino
    ; st_size
    ; st_mtime
    ; st_ctime
    ; st_perm
    ; st_uid
    ; st_gid
    ; _
    } ->
    Some
      { fs_dev = st_dev
      ; fs_ino = st_ino
      ; fs_size = st_size
      ; fs_mtime = st_mtime
      ; fs_ctime = st_ctime
      ; fs_perm = st_perm
      ; fs_uid = st_uid
      ; fs_gid = st_gid
      }
  | { Unix.st_kind =
        Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK
    ; _
    } -> None
  | exception Unix.Unix_error _ -> None
;;

let file_stamp_equal (a : file_stamp) (b : file_stamp) =
  a.fs_dev = b.fs_dev
  && a.fs_ino = b.fs_ino
  && a.fs_size = b.fs_size
  && Float.equal a.fs_mtime b.fs_mtime
  && Float.equal a.fs_ctime b.fs_ctime
  && a.fs_perm = b.fs_perm
  && a.fs_uid = b.fs_uid
  && a.fs_gid = b.fs_gid
;;

let month_dirs_for ~base_dir (days : Dated_jsonl_kept_days.day list) =
  let rec collect seen acc = function
    | [] -> List.rev acc
    | (day : Dated_jsonl_kept_days.day) :: rest ->
      if String.length day.date >= 7
      then (
        let month = String.sub day.date 0 7 in
        if List.exists (String.equal month) seen
        then collect seen acc rest
        else collect (month :: seen) (Filename.concat base_dir month :: acc) rest)
      else collect seen acc rest
  in
  collect [] [] days
;;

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
      List.rev data.events_rev :: chunks, unreadable + data.unreadable_rows)
  in
  List.concat (List.rev chunks_rev), unreadable_rows
;;

type store_stamps =
  { root_obs : dir_observation
  ; month_obs : (string * dir_observation) list
  ; file_stamps : (string * file_stamp) list
  }

type cached_reading =
  { cr_kept : day_loop_data Dated_jsonl_kept_days.t
  ; cr_max_below_start : float
  ; cr_min_ge_start : float
  ; cr_max_le_end : float
  ; cr_min_gt_end : float
  ; cr_reading : reading
  }

type cached_store =
  { days_dates : string list
  ; kept : day_loop_data Dated_jsonl_kept_days.t
  ; events : Workspace_task_loop_event.t list
  ; unreadable_rows : int
  ; stamps : store_stamps option
  ; last_reading : cached_reading option
  }

let task_loop_cache_max_stores = 16
let task_loop_cache_mu = Stdlib.Mutex.create ()
let task_loop_cache : (string, cached_store) Hashtbl.t = Hashtbl.create 4

let stamps_match_live ~now ~base_dir (stamps : store_stamps) =
  dir_obs_settled_equal ~now stamps.root_obs (observe_dir base_dir)
  && List.for_all
       (fun (dir_path, expected) ->
         dir_obs_settled_equal ~now expected (observe_dir dir_path))
       stamps.month_obs
  && List.for_all
       (fun (file_path, expected) ->
         match lstat_regular_file file_path with
         | Some observed ->
           file_stamp_equal expected observed
           && is_settled ~now ~mtime:observed.fs_mtime ~ctime:observed.fs_ctime
         | None -> false)
       stamps.file_stamps
;;

let capture_file_stamps ~now paths =
  let rec loop acc = function
    | [] -> Some (List.rev acc)
    | path :: rest ->
      (match lstat_regular_file path with
       | Some st when is_settled ~now ~mtime:st.fs_mtime ~ctime:st.fs_ctime ->
         loop ((path, st) :: acc) rest
       | Some _ | None -> None)
  in
  loop [] paths
;;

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
;;

let compute_reading_with_bounds ~kept ~events ~unreadable_rows ~window_start ~window_end =
  let loop = of_events ~window_start ~window_end events in
  let reading = { loop; unreadable_rows } in
  if Float.is_finite window_start
     && Float.is_finite window_end
     && Float.compare window_start window_end <= 0
  then (
    let max_below_start = ref Float.neg_infinity in
    let min_ge_start = ref Float.infinity in
    let max_le_end = ref Float.neg_infinity in
    let min_gt_end = ref Float.infinity in
    let all_finite = ref true in
    List.iter
      (fun event ->
        let at = recorded_at event in
        if not (Float.is_finite at)
        then all_finite := false
        else (
          if Float.compare at window_start < 0
          then (if Float.compare at !max_below_start > 0 then max_below_start := at)
          else if Float.compare at !min_ge_start < 0
          then min_ge_start := at;
          if Float.compare at window_end <= 0
          then (if Float.compare at !max_le_end > 0 then max_le_end := at)
          else if Float.compare at !min_gt_end < 0
          then min_gt_end := at))
      events;
    let cached =
      if !all_finite
      then
        Some
          { cr_kept = kept
          ; cr_max_below_start = !max_below_start
          ; cr_min_ge_start = !min_ge_start
          ; cr_max_le_end = !max_le_end
          ; cr_min_gt_end = !min_gt_end
          ; cr_reading = reading
          }
      else None
    in
    reading, cached)
  else reading, None
;;

let try_cached_reading cached ~window_start ~window_end =
  if not
       (Float.is_finite window_start
        && Float.is_finite window_end
        && Float.compare window_start window_end <= 0)
  then None
  else (
    match cached.last_reading with
    | Some cr
      when cr.cr_kept == cached.kept
           && Float.compare window_start cr.cr_max_below_start > 0
           && Float.compare window_start cr.cr_min_ge_start <= 0
           && Float.compare window_end cr.cr_max_le_end >= 0
           && Float.compare window_end cr.cr_min_gt_end < 0 ->
      Some
        { cr.cr_reading with
          loop = { cr.cr_reading.loop with window_start; window_end }
        }
    | Some _ | None -> None)
;;

let store_cached_entry base_dir entry =
  Stdlib.Mutex.protect task_loop_cache_mu (fun () ->
    if not (Hashtbl.mem task_loop_cache base_dir)
       && Hashtbl.length task_loop_cache >= task_loop_cache_max_stores
    then Hashtbl.clear task_loop_cache;
    Hashtbl.replace task_loop_cache base_dir entry)
;;

let update_cached_reading base_dir ~expected last_reading =
  Stdlib.Mutex.protect task_loop_cache_mu (fun () ->
    match Hashtbl.find_opt task_loop_cache base_dir with
    | Some current when current == expected ->
      Hashtbl.replace task_loop_cache base_dir { current with last_reading }
    | Some _ | None -> ())
;;

let read_uncached store ~window_start ~window_end =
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

let read config ~window_start ~window_end =
  (* The handle only names where the store is. It is not closed:
     [Dated_jsonl.close] drops the shared append writer of today's file, which
     belongs to whoever is writing the log. *)
  let store =
    Dated_jsonl.open_store
      (Dated_jsonl.Store.at (Workspace.dated_store_root config) Dated_jsonl.Store.Root.Events)
  in
  if not (Float.is_finite window_start && Float.is_finite window_end)
     || window_start < 0.0
     || window_end < 0.0
  then read_uncached store ~window_start ~window_end
  else (
    let since_day = Jsonl_writer.day_key ~ts:window_start in
    let until_day = Jsonl_writer.day_key ~ts:window_end in
    if String.compare since_day until_day > 0
    then Error (Dated_jsonl.Invalid_date_range { since = since_day; until = until_day })
    else (
      let base_dir = Dated_jsonl.base_dir store in
      let days =
        Dated_jsonl_kept_days.days_between
          ~since:(Float.min window_start window_end)
          ~until:(Float.max window_start window_end)
      in
      let days_dates = List.map (fun (day : Dated_jsonl_kept_days.day) -> day.date) days in
      let prior =
        Stdlib.Mutex.protect task_loop_cache_mu (fun () ->
          Hashtbl.find_opt task_loop_cache base_dir)
      in
      let now_before = Unix.gettimeofday () in
      let warm_hit =
        match prior with
        | Some cached
          when List.equal String.equal cached.days_dates days_dates ->
          (match cached.stamps with
           | Some stamps when stamps_match_live ~now:now_before ~base_dir stamps ->
             Some cached
           | Some _ | None -> None)
        | Some _ | None -> None
      in
      match warm_hit with
      | Some cached ->
        (match try_cached_reading cached ~window_start ~window_end with
         | Some reading -> Ok reading
         | None ->
           let reading, last_reading =
             compute_reading_with_bounds
               ~kept:cached.kept
               ~events:cached.events
               ~unreadable_rows:cached.unreadable_rows
               ~window_start
               ~window_end
           in
           update_cached_reading base_dir ~expected:cached last_reading;
           Ok reading)
      | None ->
        let month_dirs = month_dirs_for ~base_dir days in
        let root_before = observe_dir base_dir in
        let months_before = capture_dir_observations ~now:now_before month_dirs in
        let previous_kept =
          match prior with
          | Some cached -> cached.kept
          | None -> Dated_jsonl_kept_days.empty
        in
        (match
           Dated_jsonl_kept_days.refresh
             store
             ~days
             ~init:empty_day_data
             ~f:fold_day_entry
             previous_kept
         with
         | Ok kept ->
           let events, unreadable_rows = collect_kept_data kept in
           let reading, last_reading =
             compute_reading_with_bounds
               ~kept
               ~events
               ~unreadable_rows
               ~window_start
               ~window_end
           in
           let now_after = Unix.gettimeofday () in
           let stamps =
             match root_before, months_before with
             | Dir_unusable, (None | Some _)
             | (Dir_missing | Dir_present _), None -> None
             | (Dir_missing | Dir_present _) as root_before, Some months_before ->
               let root_after = observe_dir base_dir in
               let root_ok =
                 dir_obs_settled_equal ~now:now_before root_before root_after
                 && dir_obs_settled_equal ~now:now_after root_before root_after
               in
               if not root_ok
               then None
               else (
                 match
                   Dated_jsonl.range_day_file_paths_result
                     store
                     ~since:since_day
                     ~until:until_day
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
                   if not months_ok
                   then None
                   else (
                     match capture_file_stamps ~now:now_after paths with
                     | None -> None
                     | Some file_stamps ->
                       let files_settled_before =
                         List.for_all
                           (fun (_, st) ->
                             is_settled ~now:now_before ~mtime:st.fs_mtime ~ctime:st.fs_ctime)
                           file_stamps
                       in
                       if files_settled_before
                       then
                         Some
                           { root_obs = root_after
                           ; month_obs = months_before
                           ; file_stamps
                           }
                       else None))
           in
           store_cached_entry
             base_dir
             { days_dates; kept; events; unreadable_rows; stamps; last_reading };
           Ok reading
         | Error (Dated_jsonl.Io_error { operation = Dated_jsonl.Read_file; _ }) ->
           Stdlib.Mutex.protect task_loop_cache_mu (fun () ->
             Hashtbl.remove task_loop_cache base_dir);
           read_uncached store ~window_start ~window_end
         | Error
             ( Dated_jsonl.Invalid_offset _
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
                 } ) as error ->
           Stdlib.Mutex.protect task_loop_cache_mu (fun () ->
             Hashtbl.remove task_loop_cache base_dir);
           error)))
;;
