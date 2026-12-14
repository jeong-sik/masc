(** Durable telemetry coverage gaps.

    This store records write-path failures that leave one telemetry lane behind
    another.  Unified telemetry can then surface the gap even when the primary
    lane itself has no fresh rows to read. *)

(* [masc_root] is [<base>/.masc]. *)
let location masc_root =
  Dated_jsonl.Store.(at (root_of_masc_dir masc_root) Root.Telemetry_coverage_gaps)

let store_dir masc_root = Dated_jsonl.Store.dir (location masc_root)

let string_opt_json = function
  | Some value when String.trim value <> "" -> `String value
  | _ -> `Null

(* Derive (raw_error, error_class) from the optional [exn] /
   [error] inputs.  When both are present, [error] wins for the wire
   value (caller's explicit string is authoritative) while [exn] is
   still used for the typed errno match. A text-only error has class [Other]. *)
let derive_error_and_class ~error ~exn =
  match exn, error with
  | Some e, Some explicit ->
      let cls = System_error_class.classify_exn e in
      (Some explicit, Some cls)
  | Some e, None ->
      let cls = System_error_class.classify_exn e in
      (Some (Printexc.to_string e), Some cls)
  | None, Some s -> (Some s, Some (System_error_class.Other s))
  | None, None -> (None, None)

let class_json = function
  | None -> `Null
  | Some cls -> `String (System_error_class.to_short_tag cls)

type change = {
  canonical_masc_root : string;
  source : string;
  keeper_name : string option;
}

type listener = { callback : change -> unit }
let listeners : listener list Atomic.t = Atomic.make []
let notification_failures = Atomic.make 0
let failed_notifications () = Atomic.get notification_failures

let rec update_listeners change =
  let before = Atomic.get listeners in
  if not (Atomic.compare_and_set listeners before (change before)) then
    update_listeners change
;;

let subscribe_changed callback =
  let listener = {callback} in
  update_listeners (fun before -> listener :: before);
  fun () -> update_listeners (List.filter (fun existing -> existing != listener))
;;

let notify_changed change =
  List.iter (fun listener ->
    match listener.callback change with
    | () -> ()
    | exception _ ->
        (* cancel-guard-ok: commit observations must not replace the writer's outcome,
           including cancellation delivered by a listener. No I/O here. *)
        ignore (Atomic.fetch_and_add notification_failures 1))
    (Atomic.get listeners)
;;

let record_generation = Atomic.make 0

let record ~masc_root ~source ~producer ~durable_store ~dashboard_surface
    ~stale_reason ?keeper_name ?trace_id ?error ?exn () =
  let canonical_masc_root = Fs_compat.realpath_lenient masc_root in
  let raw_error, error_class = derive_error_and_class ~error ~exn in
  (* The OTel counter was severed in #20189 (retired scrape-backend
     purge) without an Otel_metric_store replacement; every coverage-gap
     record must also bump the counter so dashboards see gaps without
     reading the JSONL store. *)
  Otel_metric_store_core.inc_counter
    Otel_builtin_metric_names.metric_telemetry_coverage_gap
    ~labels:
      [
        ("source", source);
        ("producer", producer);
        ("dashboard_surface", dashboard_surface);
        ("stale_reason", stale_reason);
      ]
    ();
  let store = Dated_jsonl.open_store (location masc_root) in
  let now = Time_compat.now () in
  let json =
    `Assoc
      [
        ("schema", `String "masc.telemetry_coverage_gap.v1");
        ("ts", `Float now);
        ("ts_iso", `String (Masc_domain.iso8601_of_unix_seconds now));
        ("source", `String source);
        ("producer", `String producer);
        ("durable_store", `String durable_store);
        ("dashboard_surface", `String dashboard_surface);
        ("stale_reason", `String stale_reason);
        ("keeper_name", string_opt_json keeper_name);
        ("trace_id", string_opt_json trace_id);
        ("error", string_opt_json raw_error);
        ("error_class", class_json error_class);
      ]
  in
  Atomic.incr record_generation;
  Fun.protect
    ~finally:(fun () ->
      Atomic.incr record_generation;
      notify_changed {canonical_masc_root; source; keeper_name})
    (fun () ->
      match Dated_jsonl.append_notifying_commit store json ~on_committed:ignore with
      | () -> ()
      | exception Dated_jsonl.Append_guard_skipped -> ())

type stat_stamp = {
  st_dev : int;
  st_ino : int;
  st_size : int;
  st_mtime : float;
  st_ctime : float;
  st_perm : int;
  st_uid : int;
  st_gid : int;
}

let recent_settle_s = 0.05
let recent_cache_max_entries = 32
let recent_cache_max_months = 16
let recent_cache_max_files = 64

let stamp_equal (a : stat_stamp) (b : stat_stamp) =
  a.st_dev = b.st_dev
  && a.st_ino = b.st_ino
  && a.st_size = b.st_size
  && Float.equal a.st_mtime b.st_mtime
  && Float.equal a.st_ctime b.st_ctime
  && a.st_perm = b.st_perm
  && a.st_uid = b.st_uid
  && a.st_gid = b.st_gid

let stamp_settled ~now (s : stat_stamp) =
  now -. s.st_mtime >= recent_settle_s && now -. s.st_ctime >= recent_settle_s

let lstat_of_kind ~expected path =
  match Unix.lstat path with
  | st ->
    if st.Unix.st_kind = expected then
      Some
        { st_dev = st.Unix.st_dev
        ; st_ino = st.Unix.st_ino
        ; st_size = st.Unix.st_size
        ; st_mtime = st.Unix.st_mtime
        ; st_ctime = st.Unix.st_ctime
        ; st_perm = st.Unix.st_perm
        ; st_uid = st.Unix.st_uid
        ; st_gid = st.Unix.st_gid
        }
    else None
  | exception Unix.Unix_error _ -> None

type cached_recent = {
  cr_gen : int;
  cr_root_stamp : stat_stamp;
  cr_month_stamps : (string * stat_stamp) list;
  cr_file_stamps : (string * stat_stamp) list;
  cr_rows : Yojson.Safe.t list;
}

let recent_cache_mu = Stdlib.Mutex.create ()
let recent_cache : (string * int, cached_recent) Hashtbl.t = Hashtbl.create 8

let capture_store_stamps ~now_before ~now_after dir =
  match lstat_of_kind ~expected:Unix.S_DIR dir with
  | None -> None
  | Some root_stamp
    when not (stamp_settled ~now:now_before root_stamp && stamp_settled ~now:now_after root_stamp) ->
    None
  | Some root_stamp ->
    let entries =
      try Some (Sys.readdir dir |> Array.to_list)
      with Sys_error _ | Unix.Unix_error _ -> None
    in
    (match entries with
     | None -> None
     | Some names ->
       let rec walk_months month_acc file_acc month_count file_count = function
         | [] -> Some (root_stamp, List.rev month_acc, List.rev file_acc)
         | name :: rest ->
           if month_count >= recent_cache_max_months then None
           else
             let mpath = Filename.concat dir name in
             (match lstat_of_kind ~expected:Unix.S_DIR mpath with
              | None -> None
              | Some mstamp
                when not
                       (stamp_settled ~now:now_before mstamp
                        && stamp_settled ~now:now_after mstamp) -> None
              | Some mstamp ->
                let files =
                  try Some (Sys.readdir mpath |> Array.to_list)
                  with Sys_error _ | Unix.Unix_error _ -> None
                in
                (match files with
                 | None -> None
                 | Some fnames ->
                   let rec walk_files facc fcount = function
                     | [] -> Some (facc, fcount)
                     | fname :: frest ->
                       if fcount >= recent_cache_max_files then None
                       else
                         let fpath = Filename.concat mpath fname in
                         (match lstat_of_kind ~expected:Unix.S_REG fpath with
                          | Some fstamp
                            when stamp_settled ~now:now_before fstamp
                                 && stamp_settled ~now:now_after fstamp ->
                            walk_files ((fpath, fstamp) :: facc) (fcount + 1) frest
                          | Some _ | None -> None)
                   in
                   (match walk_files file_acc file_count fnames with
                    | None -> None
                    | Some (file_acc, file_count) ->
                      walk_months
                        ((mpath, mstamp) :: month_acc)
                        file_acc
                        (month_count + 1)
                        file_count
                        rest)))
       in
       walk_months [] [] 0 0 names)

let cached_recent_matches ~now ~gen dir (entry : cached_recent) =
  entry.cr_gen = gen
  && (match lstat_of_kind ~expected:Unix.S_DIR dir with
      | Some st -> stamp_equal entry.cr_root_stamp st && stamp_settled ~now st
      | None -> false)
  && List.for_all
       (fun (mpath, expected) ->
         match lstat_of_kind ~expected:Unix.S_DIR mpath with
         | Some st -> stamp_equal expected st && stamp_settled ~now st
         | None -> false)
       entry.cr_month_stamps
  && List.for_all
       (fun (fpath, expected) ->
         match lstat_of_kind ~expected:Unix.S_REG fpath with
         | Some st -> stamp_equal expected st && stamp_settled ~now st
         | None -> false)
       entry.cr_file_stamps

let read_recent ~masc_root ~n =
  if n <= 0 then []
  else
    let dir = store_dir masc_root in
    let key = (dir, n) in
    match lstat_of_kind ~expected:Unix.S_DIR dir with
    | None ->
      Stdlib.Mutex.protect recent_cache_mu (fun () -> Hashtbl.remove recent_cache key);
      if not (Sys.file_exists dir) then []
      else Dated_jsonl.read_recent (Dated_jsonl.open_store (location masc_root)) n
    | Some root_before ->
      let now_before = Unix.gettimeofday () in
      let gen_before = Atomic.get record_generation in
      let hit =
        if not (stamp_settled ~now:now_before root_before) then None
        else
          let entry_opt =
            Stdlib.Mutex.protect recent_cache_mu (fun () ->
              Hashtbl.find_opt recent_cache key)
          in
          match entry_opt with
          | Some entry when cached_recent_matches ~now:now_before ~gen:gen_before dir entry ->
            Some entry.cr_rows
          | Some _ | None -> None
      in
      (match hit with
       | Some rows -> rows
       | None ->
         let rows = Dated_jsonl.read_recent (Dated_jsonl.open_store (location masc_root)) n in
         let now_after = Unix.gettimeofday () in
         let gen_after = Atomic.get record_generation in
         let to_store =
           if gen_before <> gen_after then None
           else
             match capture_store_stamps ~now_before ~now_after dir with
             | Some (cr_root_stamp, cr_month_stamps, cr_file_stamps)
               when stamp_equal root_before cr_root_stamp ->
               Some { cr_gen = gen_after; cr_root_stamp; cr_month_stamps; cr_file_stamps; cr_rows = rows }
             | Some _ | None -> None
         in
         Stdlib.Mutex.protect recent_cache_mu (fun () ->
           match to_store with
           | None -> Hashtbl.remove recent_cache key
           | Some entry ->
             if not (Hashtbl.mem recent_cache key)
                && Hashtbl.length recent_cache >= recent_cache_max_entries
             then Hashtbl.clear recent_cache;
             Hashtbl.replace recent_cache key entry);
         rows)
