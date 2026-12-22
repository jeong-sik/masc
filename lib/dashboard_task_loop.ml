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
      data.events_rev :: chunks, unreadable + data.unreadable_rows)
  in
  timeline (List.fold_left (fun acc rows -> List.rev_append rows acc) [] chunks_rev),
  unreadable_rows
;;

type store_stamps =
  { root_obs : dir_observation
  ; month_obs : (string * dir_observation) list
  ; file_stamps : (string * file_stamp) list
  }

type cached_reading =
  { bounds : bounds
  ; reading : reading
  }

type cached_store =
  { days_dates : string list
  ; kept : day_loop_data Dated_jsonl_kept_days.t
  ; events : Workspace_task_loop_event.t array
  ; unreadable_rows : int
  ; stamps : store_stamps option
  ; last_reading : cached_reading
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

let reading_for events ~unreadable_rows ~window_start ~window_end bounds =
  let loop = measure ~window_start ~window_end events bounds in
  { bounds; reading = { loop; unreadable_rows } }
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
        let current = bounds cached.events ~window_start ~window_end in
        if cached.last_reading.bounds = current then (
          let reading = cached.last_reading.reading in
          Ok { reading with loop = { reading.loop with window_start; window_end } })
        else (
          let last_reading =
            reading_for cached.events ~unreadable_rows:cached.unreadable_rows
              ~window_start ~window_end current
          in
          update_cached_reading base_dir ~expected:cached last_reading;
          Ok last_reading.reading)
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
           let last_reading =
             reading_for events ~unreadable_rows ~window_start ~window_end
               (bounds events ~window_start ~window_end)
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
           Ok last_reading.reading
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
