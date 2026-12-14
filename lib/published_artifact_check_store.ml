module Check = Published_artifact_check
module Artifacts = Published_artifact_store

type error =
  | Invalid of string
  | Artifact_error of Artifacts.error
  | Conflict of Check.t option
  | Unavailable of string
  | Commit_uncertain of Check.t
type listing = { checks : Check.t list; diagnostics : (string * string) list }

open Result.Syntax
let error_message = function
  | Invalid message | Unavailable message -> message
  | Artifact_error error -> Artifacts.error_message error
  | Conflict _ -> "artifact check changed; refresh before changing it"
  | Commit_uncertain _ -> "artifact check may have been saved; reread before retrying"

let dirname = "published_artifact_checks"

let root ~base_path =
  Filename.concat (Common.masc_dir_from_base_path ~base_path) dirname
let filename (target : Check.target) =
  target.id ^ "-r" ^ string_of_int target.revision ^ ".json"
let path ~base_path target = Filename.concat (root ~base_path) (filename target)

let protect f = try f () with
  | Sys_error message -> Error (Unavailable message)
  | Unix.Unix_error (error, operation, _) ->
    Error (Unavailable (operation ^ ": " ^ Unix.error_message error))

let directory_entries ~base_path =
  match Fs_compat.read_owned_directory_if_present ~owner_uid:(Unix.geteuid ())
    ~ownership_root:base_path (root ~base_path) with
  | Ok entries -> Ok entries
  | Error error -> Error (Unavailable (Fs_compat.owned_regular_file_read_error_to_string error))

let read_snapshot ~base_path name =
  let file = Filename.concat (root ~base_path) name in
  Fs_compat.read_owned_private_jsonl_durable_locked_result
    ~owner_uid:(Unix.geteuid ()) ~ownership_root:base_path
    ~permissions:Fs_compat.Owned_regular file ~after:None
  |> Result.map_error (function
    | Fs_compat.Owned_admission_failed {role; _}
    | Owned_private_permissions_required {role; _} ->
      (match role with
       | Fs_compat.Owned_data -> Unavailable "artifact check could not be read"
       | Owned_stable_lock -> Unavailable "artifact check lock is not an owned regular file")
    | Owned_transaction_failed error ->
      Unavailable (Fs_compat.private_jsonl_transaction_error_to_string error))

let decode_snapshot name (snapshot : Fs_compat.private_jsonl_read) =
  if Fs_compat.Private_jsonl_cursor.is_missing snapshot.cursor then Ok None
  else
    let content = snapshot.bytes in
    if not (String.is_valid_utf_8 content) then Error (Unavailable "artifact check is not valid UTF-8")
    else match Yojson.Safe.from_string content with
      | json ->
        (match Check.of_json json with
         | Error message -> Error (Unavailable ("invalid artifact check: " ^ message))
         | Ok check ->
           if String.equal name (filename check.target) then Ok (Some check)
           else Error (Unavailable "artifact check filename identity mismatch"))
      | exception Yojson.Json_error _ -> Error (Unavailable "invalid artifact check JSON")

let load_file ~base_path name =
  let* snapshot = read_snapshot ~base_path name in
  decode_snapshot name snapshot

type check_stat_stamp = {
  cs_dev : int;
  cs_ino : int;
  cs_size : int;
  cs_mtime : float;
  cs_ctime : float;
  cs_perm : int;
  cs_uid : int;
  cs_gid : int;
}

let equal_check_stat_stamp a b =
  a.cs_dev = b.cs_dev
  && a.cs_ino = b.cs_ino
  && a.cs_size = b.cs_size
  && Float.equal a.cs_mtime b.cs_mtime
  && Float.equal a.cs_ctime b.cs_ctime
  && a.cs_perm = b.cs_perm
  && a.cs_uid = b.cs_uid
  && a.cs_gid = b.cs_gid

let check_stamp_of_stats (st : Unix.stats) =
  {
    cs_dev = st.Unix.st_dev;
    cs_ino = st.Unix.st_ino;
    cs_size = st.Unix.st_size;
    cs_mtime = st.Unix.st_mtime;
    cs_ctime = st.Unix.st_ctime;
    cs_perm = st.Unix.st_perm;
    cs_uid = st.Unix.st_uid;
    cs_gid = st.Unix.st_gid;
  }

let check_stamp_is_settled ~now stamp =
  now -. stamp.cs_mtime > 0.05 && now -. stamp.cs_ctime > 0.05

let lstat_owned_kind ~now ~owner_uid expected path =
  match Unix.lstat path with
  | st when st.Unix.st_kind = expected && st.Unix.st_uid = owner_uid ->
      let stamp = check_stamp_of_stats st in
      if check_stamp_is_settled ~now stamp then Some stamp else None
  | _st -> None
  | exception Unix.Unix_error _ -> None

type check_lock_obs =
  | Check_lock_missing
  | Check_lock_regular of check_stat_stamp

let observe_check_lock ~now ~owner_uid lock_path =
  match Unix.lstat lock_path with
  | st -> (
      match st.Unix.st_kind with
      | Unix.S_REG when st.Unix.st_uid = owner_uid ->
          let stamp = check_stamp_of_stats st in
          if check_stamp_is_settled ~now stamp then
            Some (Check_lock_regular stamp)
          else None
      | Unix.S_REG | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK
      | Unix.S_FIFO | Unix.S_SOCK ->
          None)
  | exception Unix.Unix_error ((Unix.ENOENT | Unix.ENOTDIR), _, _) ->
      Some Check_lock_missing
  | exception Unix.Unix_error _ -> None

let equal_check_lock_obs a b =
  match (a, b) with
  | Check_lock_missing, Check_lock_missing -> true
  | Check_lock_regular s1, Check_lock_regular s2 -> equal_check_stat_stamp s1 s2
  | Check_lock_missing, Check_lock_regular _
  | Check_lock_regular _, Check_lock_missing ->
      false

type check_file_stamp = {
  cfs_path : string;
  cfs_stamp : check_stat_stamp;
  cfs_lock_path : string;
  cfs_lock_obs : check_lock_obs;
}

type listing_stamp = {
  pls_base_stamp : check_stat_stamp;
  pls_masc_path : string;
  pls_masc_stamp : check_stat_stamp;
  pls_dir_path : string;
  pls_dir_stamp : check_stat_stamp;
  pls_files : check_file_stamp list;
}

let listing_cache_max_entries = 16
let listing_cache_max_files = 256
let listing_cache_mu = Stdlib.Mutex.create ()
let listing_cache_forget_gen = Atomic.make 0

let listing_cache : (string, listing_stamp * listing) Hashtbl.t =
  Hashtbl.create 8

let forget_listing_cache ~base_path =
  Stdlib.Mutex.protect listing_cache_mu (fun () ->
      Atomic.incr listing_cache_forget_gen;
      Hashtbl.remove listing_cache base_path)

let is_cacheable_base_path base_path =
  String.length base_path > 0
  && not (Filename.is_relative base_path)
  && not (String.ends_with ~suffix:"/" base_path)

let observe_dir_chain ~now ~owner_uid ~base_path =
  if not (is_cacheable_base_path base_path) then None
  else
    let masc_path = Common.masc_dir_from_base_path ~base_path in
    let dir_path = root ~base_path in
    match
      ( lstat_owned_kind ~now ~owner_uid Unix.S_DIR base_path,
        lstat_owned_kind ~now ~owner_uid Unix.S_DIR masc_path,
        lstat_owned_kind ~now ~owner_uid Unix.S_DIR dir_path )
    with
    | Some base_st, Some masc_st, Some dir_st ->
        Some (base_st, masc_path, masc_st, dir_path, dir_st)
    | (Some _ | None), (Some _ | None), (Some _ | None) -> None

let observe_check_file_stamp ~now ~owner_uid ~dir name =
  let file_path = Filename.concat dir name in
  let lock_path = Fs_compat.private_jsonl_lock_path file_path in
  match
    ( lstat_owned_kind ~now ~owner_uid Unix.S_REG file_path,
      observe_check_lock ~now ~owner_uid lock_path )
  with
  | Some cfs_stamp, Some cfs_lock_obs ->
      Some
        {
          cfs_path = file_path;
          cfs_stamp;
          cfs_lock_path = lock_path;
          cfs_lock_obs;
        }
  | (Some _ | None), (Some _ | None) -> None

let listing_stamp_matches ~now ~owner_uid ~base_path (stamp : listing_stamp) =
  match observe_dir_chain ~now ~owner_uid ~base_path with
  | Some (base_st, masc_path, masc_st, dir_path, dir_st)
    when String.equal masc_path stamp.pls_masc_path
         && String.equal dir_path stamp.pls_dir_path
         && equal_check_stat_stamp base_st stamp.pls_base_stamp
         && equal_check_stat_stamp masc_st stamp.pls_masc_stamp
         && equal_check_stat_stamp dir_st stamp.pls_dir_stamp ->
      List.for_all
        (fun (f : check_file_stamp) ->
          match
            ( lstat_owned_kind ~now ~owner_uid Unix.S_REG f.cfs_path,
              observe_check_lock ~now ~owner_uid f.cfs_lock_path )
          with
          | Some actual_file, Some actual_lock ->
              equal_check_stat_stamp f.cfs_stamp actual_file
              && equal_check_lock_obs f.cfs_lock_obs actual_lock
          | (Some _ | None), (Some _ | None) -> false)
        stamp.pls_files
  | Some _ | None -> false

let list ~base_path = protect (fun () ->
  let owner_uid = Unix.geteuid () in
  let now_before = Unix.gettimeofday () in
  let cached =
    Stdlib.Mutex.protect listing_cache_mu (fun () ->
        Hashtbl.find_opt listing_cache base_path)
  in
  match cached with
  | Some (stamp, listing)
    when listing_stamp_matches ~now:now_before ~owner_uid ~base_path stamp ->
      (match Eio_guard.execution_context () with
       | Eio_guard.Eio_fiber -> Eio.Fiber.check ()
       | Eio_guard.Non_eio -> ());
      Ok listing
  | Some _ | None ->
      let start_gen = Atomic.get listing_cache_forget_gen in
      let before_dirs = observe_dir_chain ~now:now_before ~owner_uid ~base_path in
      let* entries = directory_entries ~base_path in
      let dir = root ~base_path in
      let checks, diagnostics, file_stamps_opt =
        List.fold_left
          (fun (checks, diagnostics, stamps_opt) name ->
            if not (Filename.check_suffix name ".json") then
              (checks, diagnostics, stamps_opt)
            else
              let stamps_opt =
                match (stamps_opt, before_dirs) with
                | Some acc, Some _ when List.length acc < listing_cache_max_files -> (
                    match observe_check_file_stamp ~now:now_before ~owner_uid ~dir name with
                    | Some fs -> Some (fs :: acc)
                    | None -> None)
                | (Some _ | None), (Some _ | None) -> None
              in
              match load_file ~base_path name with
              | Ok (Some check) -> (check :: checks, diagnostics, stamps_opt)
              | Ok None ->
                  ( checks,
                    (name, "artifact check disappeared during listing; refresh")
                    :: diagnostics,
                    None )
              | Error error ->
                  (checks, (name, error_message error) :: diagnostics, None))
          ([], [], Some []) (Option.value ~default:[] entries)
      in
      let listing = { checks = List.rev checks; diagnostics = List.rev diagnostics } in
      (match (entries, diagnostics, before_dirs, file_stamps_opt) with
       | Some _, [], Some (base_st, masc_path, masc_st, dir_path, dir_st), Some rev_files ->
           let candidate_stamp =
             {
               pls_base_stamp = base_st;
               pls_masc_path = masc_path;
               pls_masc_stamp = masc_st;
               pls_dir_path = dir_path;
               pls_dir_stamp = dir_st;
               pls_files = List.rev rev_files;
             }
           in
           let now_after = Unix.gettimeofday () in
           if
             listing_stamp_matches ~now:now_after ~owner_uid ~base_path
               candidate_stamp
           then
             Stdlib.Mutex.protect listing_cache_mu (fun () ->
                 if Atomic.get listing_cache_forget_gen = start_gen then (
                   if
                     Hashtbl.length listing_cache >= listing_cache_max_entries
                     && not (Hashtbl.mem listing_cache base_path)
                   then Hashtbl.clear listing_cache;
                   Hashtbl.replace listing_cache base_path
                     (candidate_stamp, listing)))
       | (Some _ | None), ([] | _ :: _), (Some _ | None), (Some _ | None) -> ());
      Ok listing)

let set_with_rewrite ~rewrite ~base_path ~actor (request : Check.request) = protect (fun () ->
  let* (_, revision, _) =
    Artifacts.read ~base_path ~id:request.target.id ~revision:(Some request.target.revision)
    |> Result.map_error (fun error -> Artifact_error error) in
  let* () = if String.equal revision.body.sha256 request.target.body_sha256 then Ok ()
    else Error (Invalid "artifact revision digest mismatch") in
  let dir = root ~base_path in
  let* _ = directory_entries ~base_path in
  let* () = match Keeper_fs_durable_directory.ensure
    ~before_prepare:(fun () -> ()) ~before_directory_fsync:(fun _ -> ())
    ~ownership_root:base_path dir with
    | Ok _ -> Ok ()
    | Error _ -> Error (Unavailable "artifact check directory could not be prepared") in
  let* _ = directory_entries ~base_path in
  let file = path ~base_path request.target in
  let name = filename request.target in
  let* snapshot = read_snapshot ~base_path name in
  let* previous = decode_snapshot name snapshot in
  let* () = match previous with
    | Some check when not (Check.same_target check.target request.target) ->
      Error (Unavailable "stored check revision digest mismatch")
    | None | Some _ -> Ok () in
  let previous_change = Option.map (fun (check : Check.t) -> check.change_id) previous in
  if previous_change <> request.expected_change_id then Error (Conflict previous)
  else
    let change_id = Random_id.prefixed ~prefix:"check-" ~bytes:16 in
    let* () = if Some change_id = previous_change then Error (Unavailable "check identity collision")
      else Ok () in
    let* check = Check.create ~actor ~at:(Types_core.now_iso ()) ~change_id request
      |> Result.map_error (fun message -> Invalid message) in
    let rec failed = function
      | Fs_compat.Cursor_mismatch _ ->
        let* current = load_file ~base_path name in Error (Conflict current)
      | Rewrite_published_durability_unknown _ -> Error (Commit_uncertain check)
      | Transaction_settlement_failed {primary=Transaction_succeeded (Cursor_succeeded _);_} ->
        Error (Commit_uncertain check)
      | Transaction_settlement_failed
          {primary=Transaction_succeeded
            (Read_succeeded _ | Snapshot_succeeded _ | Cursor_precondition_succeeded _);_} as error ->
        Error (Unavailable (Fs_compat.private_jsonl_transaction_error_to_string error))
      | Transaction_settlement_failed {primary=Transaction_failed error;_} -> failed error
      | (Stable_lock_contended _ | Unexpected_stable_lock_permissions _
        | Invalid_stable_lock_state _ | Unexpected_transaction_file_kind _
        | Ambiguous_transaction_file_identity _ | Transaction_path_binding_changed _
        | Transaction_content_changed _ | Incomplete_transaction_tail _
        | Invalid_transaction_suffix | Private_jsonl_operation_failed _
        | Rewrite_stage_failed _ | Transaction_append_failed _) as error ->
        Error (Unavailable (Fs_compat.private_jsonl_transaction_error_to_string error)) in
    let outcome = Fun.protect ~finally:(fun () ->
      forget_listing_cache ~base_path;
      Dashboard_observation_commit.written ~base_path
        ~scope:`Workspace `Artifact_checks)
      (fun () -> rewrite file ~expected:snapshot.cursor (Yojson.Safe.to_string (Check.to_json check) ^ "\n")) in
    match outcome with
    | Ok _ -> Ok check
    | Error error -> failed error)

let set ~base_path ~actor request =
  set_with_rewrite ~rewrite:Fs_compat.rewrite_private_jsonl_durable_locked_at_cursor_result
    ~base_path ~actor request

module For_testing = struct
  let set_with_rewrite_io ?before_sync_rewrite_parent ~io ~base_path ~actor request =
    set_with_rewrite
      ~rewrite:(Fs_compat.rewrite_private_jsonl_durable_locked_at_cursor_with_io_for_testing
        ?before_sync_rewrite_parent ~io)
      ~base_path ~actor request
end
