type conflict =
  { from_fact_id : string
  ; to_fact_id : string
  ; reason : string
  ; members : World_memory_types.world_fact list
  }

type change =
  { seq : int
  ; kind : World_memory_types.change_event_kind
  ; fact_id : string
  ; summary : string
  ; recorded_at : float
  }

type log =
  | Log_unavailable of World_memory_store.store_error
  | Log_available of
      { last_committed_seq : int
      ; committed_changes_count : int
      ; recent : change list
      }

type available =
  { facts : World_memory_types.world_fact list
  ; edges : World_memory_types.world_edge list
  ; conflicts : conflict list
  ; digest : World_memory_types.world_digest option
  ; index_count : int
  ; log : log
  }

type t =
  | Missing
  | Available of available

let recent_limit = 20

let supporting_keepers (fact : World_memory_types.world_fact) =
  World_memory_types.keepers_of_provenance fact.provenance
;;

let support_count fact = max 1 (List.length (supporting_keepers fact))

let visible_change = function
  | World_memory_store.Private_change | Missing_change_evidence -> false
  | Claim_added _ | Claim_updated _ | Claim_retracted _
  | Shared_edge _ | Shared_index | Shared_digest -> true
;;

let rec take n = function
  | x :: rest when n > 0 -> x :: take (n - 1) rest
  | _ :: _ | [] -> []
;;

let log_of_events snapshot events max_seq =
  let classify = World_memory_store.shared_change_of_snapshot snapshot in
  let visible = List.filter (fun event -> visible_change (classify event)) events in
  let recent =
    visible
    |> List.rev
    |> take recent_limit
    |> List.map (fun (ev : World_memory_types.change_event) ->
      { seq = ev.seq
      ; kind = ev.kind
      ; fact_id = ev.target_id
      ; summary = ev.summary
      ; recorded_at = ev.recorded_at
      })
  in
  Log_available
    { last_committed_seq = max_seq
    ; committed_changes_count = List.length visible
    ; recent
    }
;;

let of_snapshot (snapshot : World_memory_store.consistent_snapshot) change_log =
  (* Never leak keeper-private scoped facts into workspace-shared World Memory views. *)
  let facts =
    List.filter
      (fun (f : World_memory_types.world_fact) ->
         (not (World_memory_types.is_private_scope f.scope))
         && World_memory_types.is_active_lifecycle f.lifecycle)
      snapshot.facts
  in
  let fact_tbl : (string, World_memory_types.world_fact) Hashtbl.t =
    Hashtbl.create (max 16 (List.length facts))
  in
  List.iter
    (fun (f : World_memory_types.world_fact) -> Hashtbl.replace fact_tbl f.fact_id f)
    facts;
  let edges =
    List.filter
      (fun (e : World_memory_types.world_edge) ->
         Hashtbl.mem fact_tbl e.from_fact_id && Hashtbl.mem fact_tbl e.to_fact_id)
      snapshot.edges
  in
  let conflicts =
    List.filter_map
      (fun (e : World_memory_types.world_edge) ->
         match e.kind with
         | World_memory_types.Contradicts ->
           Some
             { from_fact_id = e.from_fact_id
             ; to_fact_id = e.to_fact_id
             ; reason = e.reason
             ; members =
                 List.filter_map
                   (Hashtbl.find_opt fact_tbl)
                   [ e.from_fact_id; e.to_fact_id ]
             }
         | Supersedes | Refines -> None)
      edges
  in
  let log =
    match change_log with
    | Error err -> Log_unavailable err
    | Ok (events, max_seq) -> log_of_events snapshot events max_seq
  in
  { facts
  ; edges
  ; conflicts
  ; digest = snapshot.digest
  ; index_count = List.length snapshot.entries
  ; log
  }
;;

type sqlite_fp =
  { db_stat : File_version_cache.Strict.version
  ; db_change_counter : string
  ; wal_stat : File_version_cache.Strict.version option
  ; wal_salts : string option
  ; shm_stat : File_version_cache.Strict.version option
  ; shm_hdr : string option
  ; journal_stat : File_version_cache.Strict.version option
  }

let same_sqlite_fp a b =
  File_version_cache.Strict.same_version a.db_stat b.db_stat
  && String.equal a.db_change_counter b.db_change_counter
  && Option.equal File_version_cache.Strict.same_version a.wal_stat b.wal_stat
  && Option.equal String.equal a.wal_salts b.wal_salts
  && Option.equal File_version_cache.Strict.same_version a.shm_stat b.shm_stat
  && Option.equal String.equal a.shm_hdr b.shm_hdr
  && Option.equal File_version_cache.Strict.same_version a.journal_stat b.journal_stat
;;

let read_file_slice ~offset ~len path =
  match Unix.openfile path [ Unix.O_RDONLY; Unix.O_CLOEXEC ] 0 with
  | exception Unix.Unix_error _ -> None
  | fd ->
    Fun.protect
      ~finally:(fun () -> try Unix.close fd with Unix.Unix_error _ -> ())
      (fun () ->
         match Unix.fstat fd with
         | exception Unix.Unix_error _ -> None
         | { Unix.st_kind = Unix.S_REG; st_size; _ } ->
           if st_size < offset + len
           then Some ""
           else (
             match Unix.lseek fd offset Unix.SEEK_SET with
             | exception Unix.Unix_error _ -> None
             | _ ->
               let buf = Bytes.create len in
               let rec fill pos rem =
                 if rem = 0
                 then Some (Bytes.unsafe_to_string buf)
                 else (
                   match Unix.read fd buf pos rem with
                   | 0 -> None
                   | n -> fill (pos + n) (rem - n)
                   | exception Unix.Unix_error (Unix.EINTR, _, _) -> fill pos rem
                   | exception Unix.Unix_error _ -> None)
               in
               fill 0 len)
         | { Unix.st_kind = Unix.(S_DIR | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK); _ } ->
           None)
;;

let inspect_optional_regular path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Some None
  | exception Unix.Unix_error _ -> None
  | { Unix.st_kind = Unix.S_REG; _ } as stats ->
    Some (Some (File_version_cache.Strict.version_of_stats stats))
  | { Unix.st_kind = Unix.(S_DIR | S_CHR | S_BLK | S_LNK | S_FIFO | S_SOCK); _ } -> None
;;

let sqlite_fingerprint db_path =
  match File_version_cache.Strict.stat_regular db_path with
  | None -> None
  | Some db_stat ->
    (match read_file_slice ~offset:24 ~len:4 db_path with
     | Some db_change_counter when String.length db_change_counter = 4 ->
       let wal_path = db_path ^ "-wal" in
       let shm_path = db_path ^ "-shm" in
       let journal_path = db_path ^ "-journal" in
       (match
          ( inspect_optional_regular wal_path
          , inspect_optional_regular shm_path
          , inspect_optional_regular journal_path )
        with
        | Some wal_stat, Some shm_stat, Some journal_stat ->
          let wal_salts_ok =
            match wal_stat with
            | None -> Some None
            | Some _ ->
              (match read_file_slice ~offset:16 ~len:8 wal_path with
               | Some s -> Some (Some s)
               | None -> None)
          in
          let shm_hdr_ok =
            match wal_stat, shm_stat with
            | Some _, None -> None
            | None, None -> Some None
            | (Some _ | None), Some _ ->
              (match read_file_slice ~offset:0 ~len:96 shm_path with
               | Some s when String.length s = 96 ->
                 let h1 = String.sub s 0 48 in
                 let h2 = String.sub s 48 48 in
                 if String.equal h1 h2 then Some (Some h1) else None
               | Some "" when Option.is_none wal_stat -> Some (Some "")
               | Some _ | None -> None)
          in
          (match wal_salts_ok, shm_hdr_ok with
           | Some wal_salts, Some shm_hdr ->
             Some
               { db_stat
               ; db_change_counter
               ; wal_stat
               ; wal_salts
               ; shm_stat
               ; shm_hdr
               ; journal_stat
               }
           | (Some _ | None), (Some _ | None) -> None)
        | (Some _ | None), (Some _ | None), (Some _ | None) -> None)
     | Some _ | None -> None)
;;

type cached_view =
  { write_gen : int
  ; fp : sqlite_fp
  ; available : available
  }

let view_cache_max_entries = 16
let view_cache_mu = Stdlib.Mutex.create ()
let view_cache : (string, cached_view) Hashtbl.t = Hashtbl.create 4

let drop_cached_view base_path =
  Stdlib.Mutex.protect view_cache_mu (fun () -> Hashtbl.remove view_cache base_path)
;;

let read ~base_path =
  match World_memory_store.presence ~base_path with
  | Absent ->
    drop_cached_view base_path;
    Ok Missing
  | Unreadable detail ->
    drop_cached_view base_path;
    Error (World_memory_store.Db_unavailable detail)
  | Present ->
    let db_path = World_memory_store.db_path ~base_path in
    let gen_before = World_memory_store.write_generation () in
    let fp_before = sqlite_fingerprint db_path in
    let cached =
      match fp_before with
      | None -> None
      | Some fp ->
        Stdlib.Mutex.protect view_cache_mu (fun () ->
          match Hashtbl.find_opt view_cache base_path with
          | Some entry
            when Int.equal entry.write_gen gen_before
                 && same_sqlite_fp entry.fp fp ->
            Some entry.available
          | Some _ | None -> None)
    in
    (match cached with
     | Some available -> Ok (Available available)
     | None ->
       (* [read_history_snapshot] reads inactive facts too: the Superseded and
          Molted keeper-private ones still seed the private-id set the change
          classifier uses, so they never leak through a change row. [of_snapshot]
          keeps only the active shared facts. *)
       (match World_memory_store.read_history_snapshot ~base_path ~page:Tail ~limit:200 with
        | Error err ->
          drop_cached_view base_path;
          Error err
        | Ok (snapshot, change_log) ->
          let available = of_snapshot snapshot change_log in
          (match available.log, fp_before with
           | Log_available _, Some fp
             when Int.equal (World_memory_store.write_generation ()) gen_before ->
             (match sqlite_fingerprint db_path with
              | Some fp_after when same_sqlite_fp fp fp_after ->
                Stdlib.Mutex.protect view_cache_mu (fun () ->
                  if Int.equal (World_memory_store.write_generation ()) gen_before
                  then (
                    if not (Hashtbl.mem view_cache base_path)
                       && Hashtbl.length view_cache >= view_cache_max_entries
                    then Hashtbl.clear view_cache;
                    Hashtbl.replace view_cache base_path
                      { write_gen = gen_before; fp; available }))
              | Some _ | None -> drop_cached_view base_path)
           | Log_available _, (Some _ | None)
           | Log_unavailable _, (Some _ | None) ->
             drop_cached_view base_path);
          Ok (Available available)))
;;
