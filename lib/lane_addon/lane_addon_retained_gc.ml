type report = {
  kept_files : int;
  protected_in_flight : int;
  deleted_evidence_files : int;
  deleted_sequence_files : int;
  deleted_bytes : int64;
  pruned_shard_dirs : int;
}

module Names = Set.Make (String)

type retained_area = Evidence | Sequences

(* Only a JSON file names other files. *)
type content = Json | Media

type retained_file = {
  area : retained_area;
  path : string;
  shard_dir : string option;
  digest : string;
  content : content;
}

(* A retained file as it is on disk, and the digests that are written in it. *)
type inspected = { file : retained_file; stat : Unix.stats; names : string list }

(* [forgotten]: the files that go, each removable when it was looked at.
   [quiet]: a file has not been written for the grace window. *)
type chosen = {
  forgotten : inspected list;
  kept : int;
  just_written : int;
  quiet : Unix.stats -> bool;
}

let evidence_directory = "evidence"
let sequences_directory = Lane_addon_store.sequences_directory
let native_state_directory = Lane_addon_worker_state.native_state_directory

let ( let* ) = Result.bind

let is_lower_hex = function
  | '0' .. '9' | 'a' .. 'f' -> true
  | _ -> false

let digest_length = 64

let is_shard_name s =
  String.length s = 2 && is_lower_hex s.[0] && is_lower_hex s.[1]

let match_suffix ~ext name =
  let ext_len = String.length ext in
  if String.length name = digest_length + ext_len && Filename.check_suffix name ext then
    let stem = String.sub name 0 digest_length in
    if String_util.is_lowercase_sha256_hex stem then Some stem else None
  else None

let extensions = function
  | Evidence -> [ (".json", Json); (".png", Media); (".wav", Media) ]
  | Sequences -> [ (".json", Json) ]

let classify_retained_name area name =
  List.find_map
    (fun (ext, content) ->
      Option.map (fun digest -> (digest, content)) (match_suffix ~ext name))
    (extensions area)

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

(* [None]: the entry is gone since its directory was listed. *)
let lstat path =
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
  | exception Unix.Unix_error (err, _, _) ->
      Error (Printf.sprintf "lstat %s: %s" path (Unix.error_message err))
  | stat -> Ok (Some stat)

(* An entry that went away may have moved to where it was not listed. What it
   names would then be missing, so nothing may be deleted. *)
let gone path = Error (Printf.sprintf "%s: gone since it was listed" path)

let read_size = 65536

(* The digests in one regular file: the runs of lowercase hex digits that are
   exactly [digest_length] long. [before] is what [lstat] said. The opened file
   has to be the same one, because OCaml's [Unix] does not expose [O_NOFOLLOW].
   [buffer] starts with the last [digest_length] bytes that were read before, so
   a digest that two reads cut is still whole in it. *)
let read_names ~buffer path (before : Unix.stats) =
  match Unix.openfile path [ Unix.O_RDONLY; Unix.O_NONBLOCK; Unix.O_CLOEXEC ] 0 with
  | exception Unix.Unix_error (err, _, _) ->
      Error (Printf.sprintf "open %s: %s" path (Unix.error_message err))
  | fd ->
      Fun.protect
        ~finally:(fun () -> try Unix.close fd with Unix.Unix_error _ -> ())
        (fun () ->
          let rec read_on names run =
            match Unix.read fd buffer digest_length read_size with
            | exception Unix.Unix_error (Unix.EINTR, _, _) -> read_on names run
            | exception Unix.Unix_error (err, _, _) ->
                Error (Printf.sprintf "read %s: %s" path (Unix.error_message err))
            | 0 ->
                Ok
                  (if run = digest_length then
                     Names.add (Bytes.sub_string buffer 0 digest_length) names
                   else names)
            | count ->
                let names = ref names in
                let run = ref run in
                for index = digest_length to digest_length + count - 1 do
                  match Bytes.get buffer index with
                  | '0' .. '9' | 'a' .. 'f' -> incr run
                  | _ ->
                      if !run = digest_length then
                        names :=
                          Names.add
                            (Bytes.sub_string buffer (index - digest_length) digest_length)
                            !names;
                      run := 0
                done;
                Bytes.blit buffer count buffer 0 digest_length;
                read_on !names !run
          in
          match Unix.fstat fd with
          | exception Unix.Unix_error (err, _, _) ->
              Error (Printf.sprintf "fstat %s: %s" path (Unix.error_message err))
          | opened ->
              if opened.st_kind <> Unix.S_REG || not (same_identity before opened) then
                Error (Printf.sprintf "%s: file identity or kind changed during open" path)
              else read_on Names.empty 0)

(* Folds [items] on [domains] domains, this one included: each takes the next
   item that nobody took, until none is left, and the folds of all of them come
   back. After a refusal of [go_on] or [f] on one domain, none takes another
   item. The other domains end with the fold, whatever ends it: the server starts
   its own ones later, and nothing may be deleted by then. *)
let fold_on_domains ~domains ~go_on ~init ~f items =
  let items = Array.of_list items in
  let next = Atomic.make 0 in
  let rec take ~buffer folded =
    let index = Atomic.fetch_and_add next 1 in
    if index >= Array.length items then Ok folded
    else
      let* () = go_on () in
      let* folded = f ~buffer folded items.(index) in
      take ~buffer folded
  in
  let work heap () =
    let folded =
      match
        Minor_heap.apply heap;
        take ~buffer:(Bytes.create (digest_length + read_size)) init
      with
      | folded -> folded
      | exception exn -> Error (Printexc.to_string exn)
    in
    if Result.is_error folded then Atomic.set next (Array.length items);
    folded
  in
  (* The host can refuse a domain its thread, and a refusal of the system is not
     the [Failure] of the runtime. Fewer domains than asked for take longer, and
     fold the same items. *)
  let rec spawn others count =
    if count <= 0 then others
    else
      match Domain.spawn (work Minor_heap.Server) with
      | other -> spawn (other :: others) (count - 1)
      | exception (_ : exn) -> others
  in
  (* What ended a domain outside [work] is an error of its fold, and the rest are
     still joined. *)
  let join other =
    match Domain.join other with
    | folded -> folded
    | exception exn -> Error (Printexc.to_string exn)
  in
  let others = spawn [] (Int.min (Array.length items) domains - 1) in
  let mine = work Minor_heap.Runtime_default () in
  List.fold_left
    (fun folds fold ->
      let* folds = folds in
      let* fold = fold in
      Ok (fold :: folds))
    (Ok [])
    (mine :: List.map join others)

(* One entry of the live store: the digests in a file, or what a directory
   holds. *)
let visit_live ~buffer (names, below) path =
  let* stat = lstat path in
  match stat with
  | None -> gone path
  | Some stat -> (
      match stat.Unix.st_kind with
      | Unix.S_DIR -> (
          let* entries = list_dir path in
          match entries with
          | None -> gone path
          | Some entries ->
              Ok (names, List.rev_append (List.rev_map (Filename.concat path) entries) below))
      | Unix.S_REG ->
          let* found = read_names ~buffer path stat in
          Ok (Names.union found names, below)
      | Unix.S_LNK -> Error (Printf.sprintf "%s: refusing symlink in live store" path)
      | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK ->
          Error (Printf.sprintf "%s: refusing special file in live store" path))

(* The digests in every file below [paths], one level of directories at a time. *)
let rec names_below ~domains ~go_on names paths =
  match paths with
  | [] -> Ok names
  | _ :: _ ->
      let* folds =
        fold_on_domains ~domains ~go_on ~init:(Names.empty, []) ~f:visit_live paths
      in
      names_below ~domains ~go_on
        (List.fold_left (fun names (found, _) -> Names.union found names) names folds)
        (List.concat_map snd folds)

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

let list_optional_dir path =
  let* present = check_optional_dir path in
  if not present then Ok []
  else
    let* entries = list_dir path in
    Ok (Option.value entries ~default:[])

(* The retained files of one area: in its directory, and in the shards, which
   are named by the first two digits of the digests they hold. *)
let retained_files area area_dir =
  let retained_in ~shard_dir ~belongs directory names =
    List.filter_map
      (fun name ->
        match classify_retained_name area name with
        | Some (digest, content) when belongs digest ->
            Some { area; path = Filename.concat directory name; shard_dir; digest; content }
        | Some _ | None -> None)
      names
  in
  let* names = list_optional_dir area_dir in
  let shards, flat = List.partition is_shard_name names in
  List.fold_left
    (fun files shard ->
      let* files = files in
      let shard_dir = Filename.concat area_dir shard in
      let* names = list_optional_dir shard_dir in
      Ok
        (List.rev_append
           (retained_in ~shard_dir:(Some shard_dir)
              ~belongs:(fun digest -> String.equal (String.sub digest 0 2) shard)
              shard_dir names)
           files))
    (Ok (retained_in ~shard_dir:None ~belongs:(fun _ -> true) area_dir flat))
    shards

let inspect ~buffer inspected file =
  let* stat = lstat file.path in
  match stat with
  | None -> gone file.path
  | Some stat -> (
      match stat.Unix.st_kind with
      | Unix.S_REG ->
          let* names =
            match file.content with
            | Json -> read_names ~buffer file.path stat
            | Media -> Ok Names.empty
          in
          Ok ({ file; stat; names = Names.elements names } :: inspected)
      | Unix.S_LNK ->
          Error (Printf.sprintf "%s: refusing symlink in retained store" file.path)
      | Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK ->
          Error (Printf.sprintf "%s: refusing non-regular file in retained store" file.path))

let choose ?(now = Unix.gettimeofday ()) ?(in_flight_grace_sec = 300.0)
    ?(domains = Domain.recommended_domain_count ()) ?(go_on = fun () -> Ok ())
    ~lane_addons_root () =
  if not (Float.is_finite now) then Error "now must be finite"
  else if (not (Float.is_finite in_flight_grace_sec)) || in_flight_grace_sec < 0.0 then
    Error "in_flight_grace_sec must be finite and non-negative"
  else
    (* Read what the records name, in every top-level entry except retained
       blobs, retained sequences, and native worker state. *)
    let* top_entries = list_optional_dir lane_addons_root in
    let* named =
      top_entries
      |> List.filter (fun name -> not (is_excluded_top_level name))
      |> List.map (Filename.concat lane_addons_root)
      |> names_below ~domains ~go_on Names.empty
    in
    (* Look at every retained file, and read what the JSON ones name. *)
    let* evidence =
      retained_files Evidence (Filename.concat lane_addons_root evidence_directory)
    in
    let* sequences =
      retained_files Sequences (Filename.concat lane_addons_root sequences_directory)
    in
    let* inspected =
      fold_on_domains ~domains ~go_on ~init:[] ~f:inspect (List.rev_append evidence sequences)
    in
    let inspected = List.concat inspected in
    let named_in = Hashtbl.create (List.length inspected) in
    let names_of digest = Option.value (Hashtbl.find_opt named_in digest) ~default:[] in
    List.iter
      (fun { file; names; stat = _ } ->
        Hashtbl.replace named_in file.digest (List.rev_append names (names_of file.digest)))
      inspected;
    (* The proved rule says which files go. Validate every file that no record
       leads to, so safety errors fail closed with zero deletions. *)
    let quiet (stat : Unix.stats) = now -. stat.st_mtime >= in_flight_grace_sec in
    let euid = Unix.geteuid () in
    let* kept, just_written, forgotten =
      List.fold_left
        (fun counted (one, (verdict : Reference_sweep_laws.verdict)) ->
          let* kept, just_written, forgotten = counted in
          match verdict with
          | Named -> Ok (kept + 1, just_written, forgotten)
          | Just_written ->
              let* () = validate_removable_file ~euid one.file.path one.stat in
              Ok (kept, just_written + 1, forgotten)
          | Forgotten ->
              let* () = validate_removable_file ~euid one.file.path one.stat in
              Ok (kept, just_written, one :: forgotten))
        (Ok (0, 0, []))
        (Reference_sweep_laws.verdicts Names.empty Names.mem Names.add
           (fun one -> one.file.digest)
           (fun one -> quiet one.stat)
           names_of inspected (Names.elements named))
    in
    Ok { forgotten; kept; just_written; quiet }

let nothing_deleted =
  {
    kept_files = 0;
    protected_in_flight = 0;
    deleted_evidence_files = 0;
    deleted_sequence_files = 0;
    deleted_bytes = 0L;
    pruned_shard_dirs = 0;
  }

(* Unlinks one validated file, and re-checks its identity and the grace right
   before that to guard against concurrent swaps. [shards] are the shard
   directories that lost a file. *)
let delete_one ~euid ~quiet ~buffer:(_ : Bytes.t) (report, shards)
    { file; stat = expected; names = _ } =
  let* stat = lstat file.path in
  match stat with
  | None -> Ok (report, shards)
  | Some stat ->
      let* () = validate_removable_file ~euid file.path stat in
      if not (same_identity expected stat) then
        Error (Printf.sprintf "%s: retained file identity changed before unlink" file.path)
      else if not (quiet stat) then
        Ok ({ report with protected_in_flight = report.protected_in_flight + 1 }, shards)
      else
        match Unix.unlink file.path with
        | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok (report, shards)
        | exception Unix.Unix_error (err, _, _) ->
            Error (Printf.sprintf "unlink %s: %s" file.path (Unix.error_message err))
        | () ->
            let deleted_bytes =
              Int64.add report.deleted_bytes (Int64.of_int expected.Unix.st_size)
            in
            let report =
              match file.area with
              | Evidence ->
                  { report with
                    deleted_evidence_files = report.deleted_evidence_files + 1; deleted_bytes }
              | Sequences ->
                  { report with
                    deleted_sequence_files = report.deleted_sequence_files + 1; deleted_bytes }
            in
            Ok
              ( report,
                Option.fold ~none:shards ~some:(fun dir -> Names.add dir shards) file.shard_dir )

let delete ?(domains = Domain.recommended_domain_count ()) ?(go_on = fun () -> Ok ())
    { forgotten; kept; just_written; quiet } =
  let euid = Unix.geteuid () in
  let* folds =
    fold_on_domains ~domains ~go_on ~init:(nothing_deleted, Names.empty)
      ~f:(delete_one ~euid ~quiet) forgotten
  in
  let report, shards =
    List.fold_left
      (fun (all, all_shards) (one, shards) ->
        ( { all with
            protected_in_flight = all.protected_in_flight + one.protected_in_flight;
            deleted_evidence_files = all.deleted_evidence_files + one.deleted_evidence_files;
            deleted_sequence_files = all.deleted_sequence_files + one.deleted_sequence_files;
            deleted_bytes = Int64.add all.deleted_bytes one.deleted_bytes },
          Names.union all_shards shards ))
      ({ nothing_deleted with kept_files = kept; protected_in_flight = just_written }, Names.empty)
      folds
  in
  (* Prune the shard directories that this emptied. *)
  Names.fold
    (fun shard_dir report ->
      let* report = report in
      match Unix.rmdir shard_dir with
      | () -> Ok { report with pruned_shard_dirs = report.pruned_shard_dirs + 1 }
      | exception Unix.Unix_error ((Unix.ENOTEMPTY | Unix.ENOENT | Unix.EEXIST), _, _) ->
          Ok report
      | exception Unix.Unix_error (err, _, _) ->
          Error (Printf.sprintf "rmdir %s: %s" shard_dir (Unix.error_message err)))
    shards (Ok report)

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
