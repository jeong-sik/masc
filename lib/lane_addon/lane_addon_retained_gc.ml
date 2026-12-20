type report = {
  reachable_digests : int;
  kept_files : int;
  protected_in_flight : int;
  deleted_evidence_files : int;
  deleted_sequence_files : int;
  deleted_bytes : int64;
  pruned_shard_dirs : int;
}

type retained_area = Evidence | Sequences

type candidate = {
  area : retained_area;
  path : string;
  shard_dir : string option;
  expected_dev : int;
  expected_ino : int;
  expected_size : int;
}

let evidence_directory = "evidence"
let sequences_directory = Lane_addon_store.sequences_directory
let native_state_directory = Lane_addon_worker_state.native_state_directory

let zero_report =
  {
    reachable_digests = 0;
    kept_files = 0;
    protected_in_flight = 0;
    deleted_evidence_files = 0;
    deleted_sequence_files = 0;
    deleted_bytes = 0L;
    pruned_shard_dirs = 0;
  }

let ( let* ) = Result.bind

let is_lower_hex = function
  | '0' .. '9' | 'a' .. 'f' -> true
  | _ -> false

let is_sha256_hex s =
  String.length s = 64 && String.for_all is_lower_hex s

let is_shard_name s =
  String.length s = 2 && is_lower_hex s.[0] && is_lower_hex s.[1]

let match_suffix ~ext name =
  let ext_len = String.length ext in
  if String.length name = 64 + ext_len && Filename.check_suffix name ext then
    let stem = String.sub name 0 64 in
    if is_sha256_hex stem then Some stem else None
  else None

let classify_retained_name area name =
  if String.starts_with ~prefix:".tmp" name then None
  else
    match area with
    | Evidence -> (
        match match_suffix ~ext:".json" name with
        | Some _ as matched -> matched
        | None -> (
            match match_suffix ~ext:".png" name with
            | Some _ as matched -> matched
            | None -> match_suffix ~ext:".wav" name))
    | Sequences -> match_suffix ~ext:".json" name

let list_dir path =
  match Unix.opendir path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
  | exception Unix.Unix_error (err, _, _) ->
      Error (Printf.sprintf "opendir %s: %s" path (Unix.error_message err))
  | dh -> (
      let rec read_all acc =
        match Unix.readdir dh with
        | exception End_of_file -> Ok (Some (List.sort String.compare acc))
        | "." | ".." -> read_all acc
        | name -> read_all (name :: acc)
      in
      let result =
        Fun.protect
          ~finally:(fun () ->
            try Unix.closedir dh with Unix.Unix_error _ -> ())
          (fun () ->
            try read_all [] with
            | Unix.Unix_error (err, _, _) ->
                Error (Printf.sprintf "readdir %s: %s" path (Unix.error_message err)))
      in
      result)

let same_identity (a : Unix.stats) (b : Unix.stats) =
  a.st_dev = b.st_dev && a.st_ino = b.st_ino

let scan_buffer_size = 65536

(* Stream-scans a regular file for maximal 64-character lowercase hex tokens
   using O(1) memory. Rejects symlinks and non-regular files, and verifies
   device/inode match between [lstat] and [fstat] because OCaml's [Unix] does
   not expose [O_NOFOLLOW]. *)
let scan_file ~refuse_symlink ~on_digest path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ()
  | exception Unix.Unix_error (err, _, _) ->
      Error (Printf.sprintf "lstat %s: %s" path (Unix.error_message err))
  | before -> (
      match before.st_kind with
      | Unix.S_LNK ->
          if refuse_symlink then
            Error (Printf.sprintf "%s: refusing symlink in retained store" path)
          else Ok ()
      | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK ->
          if refuse_symlink then
            Error (Printf.sprintf "%s: refusing non-regular reachable file" path)
          else Ok ()
      | Unix.S_REG -> (
          match Unix.openfile path [ Unix.O_RDONLY; Unix.O_NONBLOCK; Unix.O_CLOEXEC ] 0 with
          | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ()
          | exception Unix.Unix_error (err, _, _) ->
              Error (Printf.sprintf "open %s: %s" path (Unix.error_message err))
          | fd ->
              Fun.protect
                ~finally:(fun () ->
                  try Unix.close fd with Unix.Unix_error _ -> ())
                (fun () ->
                  match Unix.fstat fd with
                  | exception Unix.Unix_error (err, _, _) ->
                      Error (Printf.sprintf "fstat %s: %s" path (Unix.error_message err))
                  | opened ->
                      if opened.st_kind <> Unix.S_REG || not (same_identity before opened) then
                        Error (Printf.sprintf "%s: file identity or kind changed during open" path)
                      else
                        let chunk = Bytes.create scan_buffer_size in
                        let run_buf = Buffer.create 64 in
                        let overflow = ref false in
                        let flush () =
                          if (not !overflow) && Buffer.length run_buf = 64 then
                            on_digest (Buffer.contents run_buf);
                          Buffer.clear run_buf;
                          overflow := false
                        in
                        let rec read_loop () =
                          match Unix.read fd chunk 0 scan_buffer_size with
                          | 0 ->
                              flush ();
                              Ok ()
                          | n ->
                              for i = 0 to n - 1 do
                                let c = Bytes.get chunk i in
                                if is_lower_hex c then begin
                                  if not !overflow then
                                    if Buffer.length run_buf < 64 then
                                      Buffer.add_char run_buf c
                                    else begin
                                      overflow := true;
                                      Buffer.clear run_buf
                                    end
                                end
                                else flush ()
                              done;
                              read_loop ()
                          | exception Unix.Unix_error (Unix.EINTR, _, _) -> read_loop ()
                          | exception Unix.Unix_error (err, _, _) ->
                              Error (Printf.sprintf "read %s: %s" path (Unix.error_message err))
                        in
                        read_loop ())))

let rec walk_live_entry ~on_digest path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ()
  | exception Unix.Unix_error (err, _, _) ->
      Error (Printf.sprintf "lstat %s: %s" path (Unix.error_message err))
  | stat -> (
      match stat.st_kind with
      | Unix.S_DIR -> (
          let* entries = list_dir path in
          match entries with
          | None -> Ok ()
          | Some names ->
              List.fold_left
                (fun acc name ->
                  let* () = acc in
                  walk_live_entry ~on_digest (Filename.concat path name))
                (Ok ()) names)
      | Unix.S_REG -> scan_file ~refuse_symlink:true ~on_digest path
      | Unix.S_LNK -> Error (Printf.sprintf "%s: refusing symlink in live store" path)
      | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK ->
          Error (Printf.sprintf "%s: refusing special file in live store" path))

let check_optional_dir path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok false
  | exception Unix.Unix_error (err, _, _) ->
      Error (Printf.sprintf "lstat %s: %s" path (Unix.error_message err))
  | stat -> (
      match stat.st_kind with
      | Unix.S_DIR -> Ok true
      | Unix.S_LNK -> Error (Printf.sprintf "%s: refusing symlink directory" path)
      | Unix.S_REG | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK ->
          Error (Printf.sprintf "%s: expected directory" path))

let scan_shard_json_if_present ~on_digest ~shard_dir ~file_path =
  let* shard_present = check_optional_dir shard_dir in
  if shard_present then scan_file ~refuse_symlink:true ~on_digest file_path else Ok ()

let is_excluded_top_level name =
  String.equal name evidence_directory
  || String.equal name sequences_directory
  || String.equal name native_state_directory

let validate_removable_file ~euid path (stat : Unix.stats) =
  match stat.st_kind with
  | Unix.S_REG ->
      if stat.st_nlink <> 1 then
        Error (Printf.sprintf "%s: refusing retained file with link count %d" path stat.st_nlink)
      else if stat.st_uid <> euid then
        Error
          (Printf.sprintf "%s: refusing retained file owned by uid %d (expected %d)" path
             stat.st_uid euid)
      else Ok ()
  | Unix.S_LNK -> Error (Printf.sprintf "%s: refusing symlink retained file" path)
  | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK ->
      Error (Printf.sprintf "%s: refusing non-regular retained file" path)

let collect_area_candidates ~euid ~now ~in_flight_grace_sec ~reachable ~area ~dir_path
    ~kept_files ~protected_in_flight ~candidates =
  let* present = check_optional_dir dir_path in
  if not present then Ok ()
  else
    let* entries = list_dir dir_path in
    match entries with
    | None -> Ok ()
    | Some names ->
        let inspect_candidate ~shard_dir ~hash full_path =
          if Hashtbl.mem reachable hash then (
            incr kept_files;
            Ok ())
          else
            match Unix.lstat full_path with
            | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ()
            | exception Unix.Unix_error (err, _, _) ->
                Error (Printf.sprintf "lstat %s: %s" full_path (Unix.error_message err))
            | stat ->
                let* () = validate_removable_file ~euid full_path stat in
                if now -. stat.st_mtime < in_flight_grace_sec then (
                  incr protected_in_flight;
                  Ok ())
                else (
                  candidates :=
                    {
                      area;
                      path = full_path;
                      shard_dir;
                      expected_dev = stat.st_dev;
                      expected_ino = stat.st_ino;
                      expected_size = stat.st_size;
                    }
                    :: !candidates;
                  Ok ())
        in
        List.fold_left
          (fun acc name ->
            let* () = acc in
            let entry_path = Filename.concat dir_path name in
            if is_shard_name name then (
              let* shard_present = check_optional_dir entry_path in
              if not shard_present then Ok ()
              else
                let* shard_entries = list_dir entry_path in
                match shard_entries with
                | None -> Ok ()
                | Some child_names ->
                    List.fold_left
                      (fun child_acc child_name ->
                        let* () = child_acc in
                        match classify_retained_name area child_name with
                        | Some hash when String.equal (String.sub hash 0 2) name ->
                            inspect_candidate ~shard_dir:(Some entry_path) ~hash
                              (Filename.concat entry_path child_name)
                        | Some _ | None -> Ok ())
                      (Ok ()) child_names)
            else (
              match classify_retained_name area name with
              | Some hash -> inspect_candidate ~shard_dir:None ~hash entry_path
              | None -> Ok ()))
          (Ok ()) names

let sweep_unreachable ?(now = Unix.gettimeofday ()) ?(in_flight_grace_sec = 300.0) ~lane_addons_root
    () =
  if not (Float.is_finite now) then Error "now must be finite"
  else if (not (Float.is_finite in_flight_grace_sec)) || in_flight_grace_sec < 0.0 then
    Error "in_flight_grace_sec must be finite and non-negative"
  else
    let* root_present = check_optional_dir lane_addons_root in
    if not root_present then Ok zero_report
    else
      let evidence_dir = Filename.concat lane_addons_root evidence_directory in
      let sequences_dir = Filename.concat lane_addons_root sequences_directory in
      let* evidence_present = check_optional_dir evidence_dir in
      let* sequences_present = check_optional_dir sequences_dir in
      let reachable = Hashtbl.create 256 in
      let worklist = Queue.create () in
      let mark hash =
        if not (Hashtbl.mem reachable hash) then (
          Hashtbl.add reachable hash ();
          Queue.push hash worklist)
      in
      (* Phase 1: fail-closed mark over every top-level entry except retained
         blobs, retained sequences, and native worker state. *)
      let* top_entries = list_dir lane_addons_root in
      let* () =
        match top_entries with
        | None -> Ok ()
        | Some names ->
            List.fold_left
              (fun acc name ->
                let* () = acc in
                if is_excluded_top_level name then Ok ()
                else walk_live_entry ~on_digest:mark (Filename.concat lane_addons_root name))
              (Ok ()) names
      in
      (* Phase 2: transitive closure through sharded and flat JSON nodes in
         [evidence/] and [sequences/]. *)
      let rec close_worklist () =
        if Queue.is_empty worklist then Ok ()
        else
          let hash = Queue.pop worklist in
          let shard = String.sub hash 0 2 in
          let filename = hash ^ ".json" in
          let* () =
            if evidence_present then
              let* () =
                scan_shard_json_if_present ~on_digest:mark
                  ~shard_dir:(Filename.concat evidence_dir shard)
                  ~file_path:(Filename.concat (Filename.concat evidence_dir shard) filename)
              in
              scan_file ~refuse_symlink:true ~on_digest:mark (Filename.concat evidence_dir filename)
            else Ok ()
          in
          let* () =
            if sequences_present then
              let* () =
                scan_shard_json_if_present ~on_digest:mark
                  ~shard_dir:(Filename.concat sequences_dir shard)
                  ~file_path:(Filename.concat (Filename.concat sequences_dir shard) filename)
              in
              scan_file ~refuse_symlink:true ~on_digest:mark (Filename.concat sequences_dir filename)
            else Ok ()
          in
          close_worklist ()
      in
      let* () = close_worklist () in
      (* Phase 3: collect and validate every sweep candidate before unlinking
         any file so safety errors fail closed with zero deletions. *)
      let euid = Unix.geteuid () in
      let kept_files = ref 0 in
      let protected_in_flight = ref 0 in
      let candidates = ref [] in
      let* () =
        collect_area_candidates ~euid ~now ~in_flight_grace_sec ~reachable ~area:Evidence
          ~dir_path:evidence_dir ~kept_files ~protected_in_flight ~candidates
      in
      let* () =
        collect_area_candidates ~euid ~now ~in_flight_grace_sec ~reachable ~area:Sequences
          ~dir_path:sequences_dir ~kept_files ~protected_in_flight ~candidates
      in
      (* Phase 4: unlink validated unreachable candidates and re-check identity
         and grace right before unlink to guard against concurrent swaps. *)
      let deleted_evidence_files = ref 0 in
      let deleted_sequence_files = ref 0 in
      let deleted_bytes = ref 0L in
      let touched_shards = Hashtbl.create 32 in
      let* () =
        List.fold_left
          (fun acc candidate ->
            let* () = acc in
            match Unix.lstat candidate.path with
            | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ()
            | exception Unix.Unix_error (err, _, _) ->
                Error (Printf.sprintf "lstat %s: %s" candidate.path (Unix.error_message err))
            | stat ->
                let* () = validate_removable_file ~euid candidate.path stat in
                if stat.st_dev <> candidate.expected_dev || stat.st_ino <> candidate.expected_ino
                then
                  Error
                    (Printf.sprintf "%s: retained file identity changed before unlink"
                       candidate.path)
                else if now -. stat.st_mtime < in_flight_grace_sec then (
                  incr protected_in_flight;
                  Ok ())
                else
                  match Unix.unlink candidate.path with
                  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ()
                  | exception Unix.Unix_error (err, _, _) ->
                      Error (Printf.sprintf "unlink %s: %s" candidate.path (Unix.error_message err))
                  | () ->
                      (match candidate.area with
                       | Evidence -> incr deleted_evidence_files
                       | Sequences -> incr deleted_sequence_files);
                      deleted_bytes := Int64.add !deleted_bytes (Int64.of_int candidate.expected_size);
                      (match candidate.shard_dir with
                       | Some shard_dir -> Hashtbl.replace touched_shards shard_dir ()
                       | None -> ());
                      Ok ())
          (Ok ()) (List.rev !candidates)
      in
      (* Phase 5: prune shard subdirectories that became empty after unlinking. *)
      let pruned_shard_dirs = ref 0 in
      let shard_list =
        Hashtbl.fold (fun shard_dir () acc -> shard_dir :: acc) touched_shards []
        |> List.sort String.compare
      in
      let* () =
        List.fold_left
          (fun acc shard_dir ->
            let* () = acc in
            match Unix.rmdir shard_dir with
            | () ->
                incr pruned_shard_dirs;
                Ok ()
            | exception Unix.Unix_error ((Unix.ENOTEMPTY | Unix.ENOENT | Unix.EEXIST), _, _) ->
                Ok ()
            | exception Unix.Unix_error (err, _, _) ->
                Error (Printf.sprintf "rmdir %s: %s" shard_dir (Unix.error_message err)))
          (Ok ()) shard_list
      in
      Ok
        {
          reachable_digests = Hashtbl.length reachable;
          kept_files = !kept_files;
          protected_in_flight = !protected_in_flight;
          deleted_evidence_files = !deleted_evidence_files;
          deleted_sequence_files = !deleted_sequence_files;
          deleted_bytes = !deleted_bytes;
          pruned_shard_dirs = !pruned_shard_dirs;
        }

let rec verify_owned_subtree ~euid path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ()
  | exception Unix.Unix_error (err, _, _) ->
      Error (Printf.sprintf "lstat %s: %s" path (Unix.error_message err))
  | stat ->
      if stat.st_uid <> euid then
        Error
          (Printf.sprintf "%s: refusing native-state entry owned by uid %d (expected %d)" path
             stat.st_uid euid)
      else
        match stat.st_kind with
        | Unix.S_DIR -> (
            let* entries = list_dir path in
            match entries with
            | None -> Ok ()
            | Some names ->
                List.fold_left
                  (fun acc name ->
                    let* () = acc in
                    verify_owned_subtree ~euid (Filename.concat path name))
                  (Ok ()) names)
        | Unix.S_REG | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK -> Ok ()

let rec remove_owned_tree ~euid path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ()
  | exception Unix.Unix_error (err, _, _) ->
      Error (Printf.sprintf "lstat %s: %s" path (Unix.error_message err))
  | stat ->
      if stat.st_uid <> euid then
        Error
          (Printf.sprintf "%s: refusing native-state entry owned by uid %d (expected %d)" path
             stat.st_uid euid)
      else
        match stat.st_kind with
        | Unix.S_DIR -> (
            let* entries = list_dir path in
            match entries with
            | None -> Ok ()
            | Some names ->
                let* () =
                  List.fold_left
                    (fun acc name ->
                      let* () = acc in
                      remove_owned_tree ~euid (Filename.concat path name))
                    (Ok ()) names
                in
                (match Unix.rmdir path with
                 | () -> Ok ()
                 | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ()
                 | exception Unix.Unix_error (err, _, _) ->
                     Error (Printf.sprintf "rmdir %s: %s" path (Unix.error_message err))))
        | Unix.S_REG | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK -> (
            match Unix.unlink path with
            | () -> Ok ()
            | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok ()
            | exception Unix.Unix_error (err, _, _) ->
                Error (Printf.sprintf "unlink %s: %s" path (Unix.error_message err)))

let sync_dir path =
  match Unix.openfile path [ Unix.O_RDONLY; Unix.O_CLOEXEC ] 0 with
  | exception Unix.Unix_error (err, _, _) ->
      Error (Printf.sprintf "open %s: %s" path (Unix.error_message err))
  | fd ->
      Fun.protect
        ~finally:(fun () -> try Unix.close fd with Unix.Unix_error _ -> ())
        (fun () ->
          match Unix.fsync fd with
          | () -> Ok ()
          | exception Unix.Unix_error (err, _, _) ->
              Error (Printf.sprintf "fsync %s: %s" path (Unix.error_message err)))

let prune_unclaimed_native_state ~lane_addons_root ~claimed_owners =
  let native_state_dir = Filename.concat lane_addons_root native_state_directory in
  let euid = Unix.geteuid () in
  match Unix.lstat native_state_dir with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok []
  | exception Unix.Unix_error (err, _, _) ->
      Error (Printf.sprintf "lstat %s: %s" native_state_dir (Unix.error_message err))
  | stat ->
      if stat.st_kind = Unix.S_LNK then
        Error (Printf.sprintf "%s: refusing symlink native-state directory" native_state_dir)
      else if stat.st_kind <> Unix.S_DIR then
        Error (Printf.sprintf "%s: expected directory for native-state" native_state_dir)
      else if stat.st_uid <> euid then
        Error
          (Printf.sprintf "%s: refusing native-state directory owned by uid %d (expected %d)"
             native_state_dir stat.st_uid euid)
      else
        let* entries = list_dir native_state_dir in
        match entries with
        | None -> Ok []
        | Some names ->
            let claimed = Hashtbl.create (List.length claimed_owners) in
            List.iter
              (fun owner ->
                Hashtbl.replace claimed (Lane_addon_worker_state.native_entry_name owner) ())
              claimed_owners;
            let unclaimed = List.filter (fun name -> not (Hashtbl.mem claimed name)) names in
            (* Fail closed: validate every unclaimed entry and its owned subtree
               before removing any directory. *)
            let* targets =
              List.fold_left
                (fun acc name ->
                  let* acc = acc in
                  let entry_path = Filename.concat native_state_dir name in
                  match Unix.lstat entry_path with
                  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok acc
                  | exception Unix.Unix_error (err, _, _) ->
                      Error (Printf.sprintf "lstat %s: %s" entry_path (Unix.error_message err))
                  | entry_stat ->
                      if entry_stat.st_kind = Unix.S_LNK then
                        Error
                          (Printf.sprintf "%s: refusing symlink entry in native-state" entry_path)
                      else if entry_stat.st_kind <> Unix.S_DIR then
                        Error
                          (Printf.sprintf "%s: refusing non-directory entry in native-state"
                             entry_path)
                      else if entry_stat.st_uid <> euid then
                        Error
                          (Printf.sprintf
                             "%s: refusing native-state entry owned by uid %d (expected %d)"
                             entry_path entry_stat.st_uid euid)
                      else
                        let* () = verify_owned_subtree ~euid entry_path in
                        Ok ((name, entry_path) :: acc))
                (Ok []) unclaimed
            in
            let targets = List.rev targets in
            let* removed =
              List.fold_left
                (fun acc (name, entry_path) ->
                  let* removed = acc in
                  let* () = remove_owned_tree ~euid entry_path in
                  Ok (name :: removed))
                (Ok []) targets
            in
            let* () = if removed = [] then Ok () else sync_dir native_state_dir in
            Ok (List.rev removed)
