open Published_artifact

type error =
  | Invalid of string
  | Missing
  | Conflict of { expected : int; actual : int }
  | Unavailable of string
  | Commit_uncertain of { id : string; revision : int; message : string }
type listing =
  { artifacts : Yojson.Safe.t list; diagnostics : (string * string) list }

open Result.Syntax
let error_message = function
  | Invalid message | Unavailable message -> message
  | Commit_uncertain { message; _ } -> message
  | Missing -> "artifact or revision not found"
  | Conflict { expected; actual } ->
    Printf.sprintf "artifact changed: expected revision %d, current revision %d" expected actual

(* A reader who is not told the cause cannot pass it on, so the operator finds
   it in the log. *)
let log_cause = function
  | Unavailable cause -> Log.Misc.warn "published artifact store unavailable: %s" cause
  | Commit_uncertain { id; revision; message } ->
    Log.Misc.warn "publication of %s revision %d may have committed: %s" id revision message
  | Invalid _ | Missing | Conflict _ -> ()

let public_error_message error =
  log_cause error;
  match error with
  | Unavailable _ -> "Artifact storage is unavailable."
  | Commit_uncertain _ -> "Artifact publication may have committed. Read the revision before retrying."
  | Invalid _ | Missing | Conflict _ -> error_message error

let withhold ~message error =
  log_cause error;
  match error with
  | Unavailable _ -> Unavailable message
  | Commit_uncertain { id; revision; message = _ } -> Commit_uncertain { id; revision; message }
  | Invalid _ | Missing | Conflict _ -> error

let dirname = "published_artifacts"

let root ~base_path =
  Filename.concat (Common.masc_dir_from_base_path ~base_path) dirname
let path ~base_path id = Filename.concat (root ~base_path) (id ^ ".json")
let share_path ~base_path id = Filename.concat (root ~base_path) (id ^ ".share")
let share_guard_path ~base_path id = Filename.concat (root ~base_path) (id ^ ".share-v3")

(* [lockf] locks belong to a process, so its in-process mutex must use the
   same key for every spelling of the same directory. The directory is
   verified before this is called; only the lock key is canonicalized. *)
let lock_path ~base_path id =
  Filename.concat (Unix.realpath (root ~base_path)) (id ^ ".lock")

let protect f =
  try f () with
  | Sys_error message -> Error (Unavailable message)
  | Unix.Unix_error (error, operation, _) ->
    Error (Unavailable (operation ^ ": " ^ Unix.error_message error))

let directory_entries ~base_path =
  match Fs_compat.read_owned_directory_if_present ~owner_uid:(Unix.geteuid ())
    ~ownership_root:base_path (root ~base_path) with
  | Ok entries -> Ok entries
  | Error error -> Error (Unavailable (Fs_compat.owned_regular_file_read_error_to_string error))

let load ~base_path id =
  match Fs_compat.load_owned_regular_file_with_snapshot ~owner_uid:(Unix.geteuid ())
    ~ownership_root:base_path (path ~base_path id) with
  | Error _ -> Error (Unavailable "artifact metadata could not be read")
  | Ok None -> Error Missing
  | Ok (Some { content = text; _ }) when not (String.is_valid_utf_8 text) ->
    Error (Unavailable "artifact metadata is not valid UTF-8")
  | Ok (Some { content = text; _ }) ->
    (match Yojson.Safe.from_string text with
     | json ->
       (match Published_artifact.of_json json with
        | Ok artifact when String.equal artifact.id id -> Ok artifact
        | Ok _ -> Error (Unavailable "artifact identity mismatch")
        | Error message -> Error (Unavailable ("invalid artifact metadata: " ^ message)))
     | exception Yojson.Json_error message -> Error (Unavailable message))

let select_revision ~revision (artifact : Published_artifact.t) =
  match revision with
  | None -> (match artifact.revisions with [] -> None | r :: _ -> Some r)
  | Some n -> List.find_opt (fun (r : revision) -> r.revision = n) artifact.revisions

let read_revision_body ~base_path (selected : revision) = protect (fun () ->
  match Tool_blob_store.fetch_bounded (Tool_blob_store.create ~base_path)
    ~sha256:selected.body.sha256 ~max_bytes:Tool_blob_store.max_served_bytes with
  | Ok (Some content) when String.length content = selected.body.bytes ->
    if String.is_valid_utf_8 content then Ok content
    else Error (Unavailable "published body is not valid UTF-8")
  | Ok None -> Error (Unavailable "published body is missing")
  | Ok (Some _) -> Error (Unavailable "published body length mismatch")
  | Error error -> Error (Unavailable (Tool_blob_store.fetch_error_to_string error)))

let read ~base_path ~id ~revision =
  if not (valid_id id) then Error (Invalid invalid_id_message)
  else protect (fun () ->
    let* entries = directory_entries ~base_path in
    let* () = match entries with None -> Error Missing | Some _ -> Ok () in
    let* artifact = load ~base_path id in
    match select_revision ~revision artifact with
    | None -> Error Missing
    | Some selected ->
      let* content = read_revision_body ~base_path selected in
      Ok (artifact, selected, content))

let read_latest ~base_path ~id =
  if not (valid_id id) then Error (Invalid invalid_id_message)
  else protect (fun () ->
    let* artifact = load ~base_path id in
    Option.to_result ~none:Missing (select_revision ~revision:None artifact))

let exists ~base_path ~id =
  if not (valid_id id) then Ok false
  else
    match protect (fun () -> load ~base_path id) with
    | Ok _ -> Ok true
    | Error Missing | Error (Invalid _) -> Ok false
    | Error (Unavailable _ | Conflict _ | Commit_uncertain _ as err) -> Error err

type artifact_stat_stamp = {
  pas_dev : int;
  pas_ino : int;
  pas_size : int;
  pas_mtime : float;
  pas_ctime : float;
  pas_perm : int;
  pas_uid : int;
  pas_gid : int;
}

let equal_artifact_stat_stamp a b =
  a.pas_dev = b.pas_dev
  && a.pas_ino = b.pas_ino
  && a.pas_size = b.pas_size
  && Float.equal a.pas_mtime b.pas_mtime
  && Float.equal a.pas_ctime b.pas_ctime
  && a.pas_perm = b.pas_perm
  && a.pas_uid = b.pas_uid
  && a.pas_gid = b.pas_gid

let artifact_stamp_of_stats (st : Unix.stats) =
  {
    pas_dev = st.Unix.st_dev;
    pas_ino = st.Unix.st_ino;
    pas_size = st.Unix.st_size;
    pas_mtime = st.Unix.st_mtime;
    pas_ctime = st.Unix.st_ctime;
    pas_perm = st.Unix.st_perm;
    pas_uid = st.Unix.st_uid;
    pas_gid = st.Unix.st_gid;
  }

let artifact_stamp_is_settled ~now stamp =
  now -. stamp.pas_mtime > 0.05 && now -. stamp.pas_ctime > 0.05

let lstat_owned_kind ~now ~owner_uid expected path =
  match Unix.lstat path with
  | st when st.Unix.st_kind = expected && st.Unix.st_uid = owner_uid ->
      let stamp = artifact_stamp_of_stats st in
      if artifact_stamp_is_settled ~now stamp then Some stamp else None
  | _st -> None
  | exception Unix.Unix_error _ -> None

type catalog_stamp = {
  pcs_base_stamp : artifact_stat_stamp;
  pcs_masc_path : string;
  pcs_masc_stamp : artifact_stat_stamp;
  pcs_dir_path : string;
  pcs_dir_stamp : artifact_stat_stamp;
  pcs_files : (string * artifact_stat_stamp) list;
}

type cached_catalog = {
  cc_stamp : catalog_stamp;
  cc_artifacts : (string * revision * string list) list;
}

let catalog_cache_max_entries = 16
let catalog_cache_max_files = 256
let catalog_cache_mu = Stdlib.Mutex.create ()
let catalog_cache_forget_gen = Atomic.make 0

let catalog_cache : (string, cached_catalog) Hashtbl.t =
  Hashtbl.create 8

let forget_catalog_cache ~base_path =
  Stdlib.Mutex.protect catalog_cache_mu (fun () ->
      Atomic.incr catalog_cache_forget_gen;
      Hashtbl.remove catalog_cache base_path)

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

let catalog_stamp_matches ~now ~owner_uid ~base_path (stamp : catalog_stamp) =
  match observe_dir_chain ~now ~owner_uid ~base_path with
  | Some (base_st, masc_path, masc_st, dir_path, dir_st)
    when String.equal masc_path stamp.pcs_masc_path
         && String.equal dir_path stamp.pcs_dir_path
         && equal_artifact_stat_stamp base_st stamp.pcs_base_stamp
         && equal_artifact_stat_stamp masc_st stamp.pcs_masc_stamp
         && equal_artifact_stat_stamp dir_st stamp.pcs_dir_stamp ->
      List.for_all
        (fun (file_path, expected) ->
          match lstat_owned_kind ~now ~owner_uid Unix.S_REG file_path with
          | Some actual -> equal_artifact_stat_stamp expected actual
          | None -> false)
        stamp.pcs_files
  | Some _ | None -> false

let catalog ~base_path = protect (fun () ->
  let owner_uid = Unix.geteuid () in
  let now_before = Unix.gettimeofday () in
  let cached =
    Stdlib.Mutex.protect catalog_cache_mu (fun () ->
        Hashtbl.find_opt catalog_cache base_path)
  in
  match cached with
  | Some entry
    when catalog_stamp_matches ~now:now_before ~owner_uid ~base_path entry.cc_stamp ->
      (match Eio_guard.execution_context () with
       | Eio_guard.Eio_fiber -> Eio.Fiber.check ()
       | Eio_guard.Non_eio -> ());
      Ok (entry.cc_artifacts, [])
  | Some _ | None ->
      let start_gen = Atomic.get catalog_cache_forget_gen in
      let before_dirs = observe_dir_chain ~now:now_before ~owner_uid ~base_path in
      let* entries = directory_entries ~base_path in
      let files = Option.value ~default:[] entries in
      let dir = root ~base_path in
      let artifacts, diagnostics, file_stamps_opt =
        List.fold_left
          (fun (entries, diagnostics, stamps_opt) filename ->
            if not (Filename.check_suffix filename ".json") then
              (entries, diagnostics, stamps_opt)
            else
              let id = Filename.remove_extension filename in
              if not (valid_id id) then
                (entries, (filename, "invalid artifact filename") :: diagnostics, None)
              else
                let file_path = Filename.concat dir filename in
                let stamps_opt =
                  match (stamps_opt, before_dirs) with
                  | Some acc, Some _ when List.length acc < catalog_cache_max_files -> (
                      match lstat_owned_kind ~now:now_before ~owner_uid Unix.S_REG file_path with
                      | Some fs -> Some ((file_path, fs) :: acc)
                      | None -> None)
                  | (Some _ | None), (Some _ | None) -> None
                in
                match load ~base_path id with
                | Ok { revisions = latest :: _ as revisions; _ } ->
                    let authors =
                      List.map (fun (revision : revision) -> revision.author) revisions
                      |> List.sort_uniq String.compare
                    in
                    ((id, latest, authors) :: entries, diagnostics, stamps_opt)
                | Ok { revisions = []; _ } ->
                    (entries, (filename, "empty revision history") :: diagnostics, None)
                | Error error ->
                    (entries, (filename, error_message error) :: diagnostics, None))
          ([], [], Some []) files
      in
      let artifacts =
        List.sort
          (fun (id_a, a, _) (id_b, b, _) ->
            let order = String.compare b.created_at a.created_at in
            if order = 0 then String.compare id_a id_b else order)
          artifacts
      in
      let diagnostics = List.rev diagnostics in
      (match (entries, diagnostics, before_dirs, file_stamps_opt) with
       | Some _, [], Some (base_st, masc_path, masc_st, dir_path, dir_st), Some rev_files ->
           let candidate_stamp =
             {
               pcs_base_stamp = base_st;
               pcs_masc_path = masc_path;
               pcs_masc_stamp = masc_st;
               pcs_dir_path = dir_path;
               pcs_dir_stamp = dir_st;
               pcs_files = List.rev rev_files;
             }
           in
           let now_after = Unix.gettimeofday () in
           if
             catalog_stamp_matches ~now:now_after ~owner_uid ~base_path
               candidate_stamp
           then
             Stdlib.Mutex.protect catalog_cache_mu (fun () ->
                 if Atomic.get catalog_cache_forget_gen = start_gen then (
                   if
                     Hashtbl.length catalog_cache >= catalog_cache_max_entries
                     && not (Hashtbl.mem catalog_cache base_path)
                   then Hashtbl.clear catalog_cache;
                   Hashtbl.replace catalog_cache base_path
                     {
                       cc_stamp = candidate_stamp;
                       cc_artifacts = artifacts;
                     }))
       | (Some _ | None), ([] | _ :: _), (Some _ | None), (Some _ | None) -> ());
      Ok (artifacts, diagnostics))

type latest_listing =
  { latest_revisions : (string * revision) list
  ; latest_diagnostics : (string * string) list
  }

let list_latest ~base_path =
  let* artifacts, diagnostics = catalog ~base_path in
  Ok
    { latest_revisions = List.map (fun (id, revision, _authors) -> (id, revision)) artifacts
    ; latest_diagnostics = diagnostics
    }

let list_with_authors ~base_path =
  let* artifacts, diagnostics = catalog ~base_path in
  let* artifacts = List.fold_left (fun collected (id, revision, authors) ->
    let* collected = collected in
    match list_summary_to_json ~id revision with
    | `Assoc fields -> Ok (`Assoc (("authors", `List (List.map (fun author -> `String author) authors)) :: fields) :: collected)
    | _ -> Error (Unavailable "invalid artifact summary")) (Ok []) artifacts in
  Ok { artifacts = List.rev artifacts; diagnostics }

module Share = Published_artifact_share

let share_receipt_dir ~base_path id = Filename.concat (root ~base_path) (id ^ ".share-receipts")
let share_receipt_path ~base_path id operation_id =
  Filename.concat (share_receipt_dir ~base_path id) operation_id

type share_error =
  | Share_invalid of string
  | Share_missing
  | Share_operation_reused
  | Share_unavailable of string
  | Share_commit_uncertain of Share.receipt

let share_error_message = function
  | Share_invalid message | Share_unavailable message -> message
  | Share_missing -> "artifact not found"
  | Share_operation_reused -> "share operation id was already used for a different request"
  | Share_commit_uncertain _ -> "share operation may have committed; reconcile the same operation id"

let withhold_share ~message = function
  | Share_unavailable cause ->
    Log.Misc.warn "published artifact share unavailable: %s" cause;
    Share_unavailable message
  | (Share_invalid _ | Share_missing | Share_operation_reused | Share_commit_uncertain _) as error ->
    error

let protect_share f =
  try f () with
  | Sys_error message -> Error (Share_unavailable message)
  | Unix.Unix_error (error, operation, _) ->
    Error (Share_unavailable (operation ^ ": " ^ Unix.error_message error))

let share_artifact_error = function
  | Invalid message -> Share_invalid message
  | Missing -> Share_missing
  | (Conflict _ | Unavailable _ | Commit_uncertain _) as error ->
    Share_unavailable (error_message error)

let load_share_text ~base_path path =
  match Fs_compat.load_owned_regular_file_with_snapshot ~owner_uid:(Unix.geteuid ())
      ~single_link:true ~ownership_root:base_path path with
  | Error _ -> Error (Share_unavailable "share metadata could not be read")
  | Ok None -> Ok None
  | Ok (Some { content; _ }) when not (String.is_valid_utf_8 content) ->
    Error (Share_unavailable "share metadata is not valid UTF-8")
  | Ok (Some { content; _ }) -> Ok (Some content)

let parse_share_json = function
  | None -> Ok None
  | Some content ->
    match Yojson.Safe.from_string content with
    | json -> Ok (Some json)
    | exception Yojson.Json_error message -> Error (Share_unavailable message)

let load_share_json ~base_path path =
  let* text = load_share_text ~base_path path in
  parse_share_json text

type share_guard =
  | Guard_absent
  | Guard_active
  | Guard_pending of { previous : string option; next : Share.t }

let active_guard_json id =
  `Assoc ["schema", `String "masc.published_artifact_share_guard.v2";
          "id", `String id; "phase", `String "active"]

let pending_guard_json ~id ~previous ~next =
  `Assoc ["schema", `String "masc.published_artifact_share_guard.v2";
          "id", `String id; "phase", `String "pending";
          "previous", Option.fold ~none:`Null ~some:(fun text -> `String text) previous;
          "next", Share.to_json next]

let decode_share_state ~id = function
  | None -> Share.initial ~id ~shared:false |> Result.map_error (function
      | Share.Invalid message -> Share_invalid message
      | Share.Operation_reused -> Share_operation_reused)
  | Some json ->
    (match Share.of_json json with
     | Ok state when String.equal (Share.id state) id -> Ok state
     | Ok _ -> Error (Share_unavailable "artifact share identity mismatch")
     | Error (Share.Invalid message) -> Error (Share_unavailable message)
     | Error Share.Operation_reused -> Error (Share_unavailable "duplicate share operation"))

let is_legacy_share = function
  | None -> true
  | Some (`Assoc fields) -> List.sort String.compare (List.map fst fields) = ["id"; "shared"]
  | Some _ -> false

let read_share_guard ~base_path ~id =
  let* guard = load_share_json ~base_path (share_guard_path ~base_path id) in
  match guard with
  | None -> Ok Guard_absent
  | Some (`Assoc fields) when
      List.equal
        (fun (k1, v1) (k2, v2) -> String.equal k1 k2 && Yojson.Safe.equal v1 v2)
        (List.sort (fun (k1, _) (k2, _) -> String.compare k1 k2) fields)
        [ "id", `String id
        ; "phase", `String "active"
        ; "schema", `String "masc.published_artifact_share_guard.v2"
        ] -> Ok Guard_active
  | Some (`Assoc fields) when
      List.sort String.compare (List.map fst fields) = ["id"; "next"; "phase"; "previous"; "schema"] ->
    (match List.assoc "schema" fields, List.assoc "id" fields, List.assoc "phase" fields with
     | `String "masc.published_artifact_share_guard.v2", `String stored_id, `String "pending"
       when String.equal stored_id id ->
       let* previous = match List.assoc "previous" fields with
         | `Null -> Ok None
         | `String text when String.is_valid_utf_8 text -> Ok (Some text)
         | _ -> Error (Share_unavailable "invalid share migration baseline") in
       let* previous_json = parse_share_json previous in
       let* initial = if is_legacy_share previous_json then decode_share_state ~id previous_json
         else Error (Share_unavailable "invalid share migration baseline") in
       let* next = decode_share_state ~id (Some (List.assoc "next" fields)) in
       (match Share.latest next with
        | Some receipt ->
          (match Share.apply initial ~publication_matches:receipt.publication_matches receipt.request with
           | Ok (Share.Recorded (expected, _)) when Share.to_json expected = Share.to_json next ->
             Ok (Guard_pending { previous; next })
           | Ok (Share.Recorded _ | Share.Replay _) | Error _ ->
             Error (Share_unavailable "invalid share migration transition"))
        | None -> Error (Share_unavailable "share migration receipt is missing"))
     | _ -> Error (Share_unavailable "invalid artifact share guard"))
  | Some _ -> Error (Share_unavailable "invalid artifact share guard")

let load_share ~base_path ~id =
  if not (valid_id id) then Error (Share_invalid invalid_id_message)
  else
    let* guard = read_share_guard ~base_path ~id in
    let* json = load_share_json ~base_path (share_path ~base_path id) in
    let legacy = is_legacy_share json in
    let* archive_present =
      if guard <> Guard_absent || not legacy then Ok false
      else match Unix.lstat (share_receipt_dir ~base_path id) with
        | _ -> Ok true
        | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok false in
    match guard with
    | Guard_pending _ -> Error (Share_unavailable "artifact share migration requires recovery")
    | Guard_active when legacy -> Error (Share_unavailable "artifact share state requires recovery")
    | Guard_absent when not legacy -> Error (Share_unavailable "artifact share state requires recovery")
    | Guard_absent when archive_present -> Error (Share_unavailable "artifact share history exists without its guard")
    | Guard_active | Guard_absent -> decode_share_state ~id json

let load_archived_receipt ~base_path ~id ~state ~operation_id =
  let* json = load_share_json ~base_path (share_receipt_path ~base_path id operation_id) in
  match json with
  | None -> Ok None
  | Some (`Assoc fields) when List.sort String.compare (List.map fst fields) = ["id"; "receipt"; "schema"] ->
    (match List.assoc "schema" fields, List.assoc "id" fields with
     | `String "masc.published_artifact_share_receipt.v1", `String stored_id when String.equal stored_id id ->
       (match Share.receipt_of_json (List.assoc "receipt" fields) with
        | Ok receipt when String.equal receipt.request.operation_id operation_id &&
            (Share.receipt_snapshot receipt).version <= (Share.snapshot state).version -> Ok (Some receipt)
        | Ok _ | Error _ -> Error (Share_unavailable "invalid archived share receipt"))
     | _ -> Error (Share_unavailable "invalid archived share receipt identity"))
  | Some _ -> Error (Share_unavailable "invalid archived share receipt")

let lookup_receipt ~base_path ~id ~state ~operation_id =
  match Share.latest state with
  | Some receipt when String.equal receipt.request.operation_id operation_id -> Ok (Some receipt)
  | Some _ | None -> load_archived_receipt ~base_path ~id ~state ~operation_id

let observed_save ~ownership_root save =
  Fun.protect ~finally:(fun () ->
    forget_catalog_cache ~base_path:ownership_root;
    Dashboard_observation_commit.written ~base_path:ownership_root
      ~scope:`Workspace `Published_artifacts)
    save

let durable_metadata_save ~ownership_root path json =
  observed_save ~ownership_root (fun () -> Keeper_fs.save_json_durable_atomic ~ownership_root path json)

let publication_matches (artifact : Published_artifact.t) (request : Share.request) =
  match artifact.revisions with
  | latest :: _ -> latest.revision = request.expected_artifact_revision
      && String.equal latest.body.sha256 request.expected_artifact_sha256
  | [] -> false

let recover_pending_share ~base_path ~id ~artifact =
  let* guard = read_share_guard ~base_path ~id in
  match guard with
  | Guard_absent | Guard_active -> Ok ()
  | Guard_pending { previous; next } ->
    let* current = load_share_text ~base_path (share_path ~base_path id) in
    let* current_json = parse_share_json current in
    let publication_unchanged = match Share.latest next with
      | Some receipt when receipt.publication_matches -> publication_matches artifact receipt.request
      | Some _ -> true
      | None -> false in
    if not publication_unchanged || (current <> previous && current_json <> Some (Share.to_json next)) then
      Error (Share_unavailable "share migration baseline changed")
    else
      let save path json =
        match durable_metadata_save ~ownership_root:base_path path json with
        | Ok () -> Ok ()
        | Error error -> Error (Share_unavailable (Keeper_fs.durable_write_error_to_string error)) in
      let* () = save (share_path ~base_path id) (Share.to_json next) in
      save (share_guard_path ~base_path id) (active_guard_json id)

let with_share_lock ~base_path ~id f =
  if not (valid_id id) then Error (Share_invalid invalid_id_message)
  else protect_share (fun () ->
    (* Do not create a lock file for every unauthenticated guessed ID. The
       owned-file read validates the directory chain without listing it; the
       locked reload below remains the authority for the actual operation. *)
    let* _ = match load ~base_path id with
      | Error Missing ->
        (match Unix.stat base_path with
         | stat when stat.Unix.st_kind = Unix.S_DIR -> Error Share_missing
         | _ -> Error (Share_unavailable "workspace root is not a directory")
         | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Error (Share_unavailable "workspace root is missing"))
      | Ok artifact -> Ok artifact
      | Error ((Invalid _ | Conflict _ | Unavailable _ | Commit_uncertain _) as error) ->
        Error (share_artifact_error error) in
    match File_lock_eio.with_durable_lock_observed
      ~lock_path:(lock_path ~base_path id) (fun () ->
        let* artifact = load ~base_path id |> Result.map_error share_artifact_error in
        let* () = recover_pending_share ~base_path ~id ~artifact in
        let* state = load_share ~base_path ~id in
        f artifact state) with
    | File_lock_eio.Lock_not_acquired error ->
      Error (Share_unavailable (File_lock_eio.durable_lock_error_to_string error))
    | File_lock_eio.Body_completed { value; release_error = None } -> value
    | File_lock_eio.Body_completed { value; release_error = Some error } ->
      Log.Misc.error "artifact share lock release: %s"
        (File_lock_eio.durable_lock_error_to_string error);
      value)

(* Capture admission and the exact revision together. Blob fetching can run
   outside the lock because the selected body is content-addressed. *)
let read_with_share_after_select ~after_select ~base_path ~id ~revision ~allow_private =
  let selected = with_share_lock ~base_path ~id (fun artifact state ->
    let snapshot = Share.snapshot state in
    if not allow_private && not snapshot.shared then Ok `Private
    else match select_revision ~revision artifact with
      | None -> Ok `Missing_revision
      | Some selected -> Ok (`Selected (snapshot, artifact, selected))) in
  match selected with
  | Error error -> Error (`Share error)
  | Ok `Private -> Ok `Private
  | Ok `Missing_revision -> Error (`Artifact Missing)
  | Ok (`Selected (snapshot, artifact, selected)) ->
    after_select ();
    let* content = read_revision_body ~base_path selected |> Result.map_error (fun error -> `Artifact error) in
    Ok (`Allowed (snapshot, artifact, selected, content))

let read_with_share ~base_path ~id ~revision ~allow_private =
  read_with_share_after_select ~after_select:(fun () -> ()) ~base_path ~id ~revision ~allow_private

let observe_share ~base_path ~id f = protect_share (fun () ->
  if not (valid_id id) then Error (Share_invalid invalid_id_message)
  else
    let* guard = read_share_guard ~base_path ~id in
    match guard with
    | Guard_pending _ -> with_share_lock ~base_path ~id (fun _artifact state -> f state)
    | Guard_absent | Guard_active ->
      let* state = load_share ~base_path ~id in
      f state)

let read_share ~base_path ~id =
  observe_share ~base_path ~id (fun state -> Ok (Share.snapshot state))

let find_share_receipt ~base_path ~id ~operation_id =
  if not (Share.valid_operation_id operation_id) then Error (Share_invalid "invalid share operation id")
  else observe_share ~base_path ~id (fun state -> lookup_receipt ~base_path ~id ~state ~operation_id)

let save_share ~save ~base_path ~id state receipt =
  match save ~ownership_root:base_path
    (share_path ~base_path id) (Share.to_json state) with
  | Ok () -> Ok receipt
  | Error (error : Keeper_fs.durable_write_error) when error.renamed ->
    Error (Share_commit_uncertain receipt)
  | Error error -> Error (Share_unavailable (Keeper_fs.durable_write_error_to_string error))

let archive_receipt ~base_path ~id ~state receipt =
  let operation_id = receipt.Share.request.operation_id in
  let* previous = load_archived_receipt ~base_path ~id ~state ~operation_id in
  match previous with
  | Some existing when existing <> receipt -> Error (Share_unavailable "share receipt identity mismatch")
  | Some _ | None ->
    let json = `Assoc ["schema", `String "masc.published_artifact_share_receipt.v1";
      "id", `String id; "receipt", Share.receipt_to_json receipt] in
    match durable_metadata_save ~ownership_root:base_path (share_receipt_path ~base_path id operation_id) json with
    | Ok () -> Ok ()
    | Error error -> Error (Share_unavailable (Keeper_fs.durable_write_error_to_string error))

let change_share_with_save ~save ~base_path ~id request =
  with_share_lock ~base_path ~id (fun artifact state ->
    if not (Share.valid_operation_id request.Share.operation_id) then Error (Share_invalid "invalid share operation id")
    else let* existing = lookup_receipt ~base_path ~id ~state ~operation_id:request.operation_id in
    match existing with
    | Some receipt when receipt.request <> request -> Error Share_operation_reused
    | Some receipt -> save_share ~save ~base_path ~id state receipt
    | None ->
      match Share.apply state ~publication_matches:(publication_matches artifact request) request with
      | Error (Share.Invalid message) -> Error (Share_invalid message)
      | Error Share.Operation_reused | Ok (Share.Replay _) -> Error Share_operation_reused
      | Ok (Share.Recorded (next, receipt)) ->
        let* guard = read_share_guard ~base_path ~id in
        match guard with
        | Guard_pending _ -> Error (Share_unavailable "artifact share migration requires recovery")
        | Guard_absent ->
          let* previous = load_share_text ~base_path (share_path ~base_path id) in
          let pending = pending_guard_json ~id ~previous ~next in
          (match durable_metadata_save ~ownership_root:base_path (share_guard_path ~base_path id) pending with
           | Error error when error.renamed -> Error (Share_commit_uncertain receipt)
           | Error error -> Error (Share_unavailable (Keeper_fs.durable_write_error_to_string error))
           | Ok () ->
             (* Once the pending guard is durable, recovery may still apply
                this request even if writing the snapshot fails before rename. *)
             (match save_share ~save ~base_path ~id next receipt with
              | Error _ -> Error (Share_commit_uncertain receipt)
              | Ok _ ->
                match durable_metadata_save ~ownership_root:base_path
                    (share_guard_path ~base_path id) (active_guard_json id) with
                | Ok () -> Ok receipt
                | Error _ -> Error (Share_commit_uncertain receipt)))
        | Guard_active ->
          let* () = match Share.latest state with
            | None -> Ok ()
            | Some previous ->
              (* A visible rename may not yet be durable. Settle it before its
                 receipt can be archived in a different directory. *)
              let* () = match save_share ~save:durable_metadata_save ~base_path ~id state previous with
                | Ok _ -> Ok ()
                | Error (Share_commit_uncertain _) ->
                  Error (Share_unavailable "previous share state could not be settled")
                | Error ((Share_invalid _ | Share_missing | Share_operation_reused | Share_unavailable _) as error) -> Error error in
              archive_receipt ~base_path ~id ~state previous in
          save_share ~save ~base_path ~id next receipt)

let change_share ~base_path ~id request =
  change_share_with_save ~save:durable_metadata_save ~base_path ~id request

let share_error_to_artifact_error = function
  | Share_invalid message -> Invalid message
  | Share_missing -> Missing
  | (Share_operation_reused | Share_unavailable _ | Share_commit_uncertain _) as error ->
    Unavailable (share_error_message error)

(* Share and publication hold the same artifact lock. Settle a prior
   authorized migration before a new revision changes its publication target. *)
let settle_share_before_publish ~base_path ~id artifact =
  let map_error result = Result.map_error share_error_to_artifact_error result in
  let* guard = read_share_guard ~base_path ~id |> map_error in
  match artifact, guard with
  | None, Guard_absent ->
    let* existing = load_share_text ~base_path (share_path ~base_path id) |> map_error in
    let* _ = load_share ~base_path ~id |> map_error in
    if Option.is_some existing then Error (Unavailable "generated artifact id has orphaned share state") else Ok ()
  | None, (Guard_active | Guard_pending _) ->
    Error (Unavailable "generated artifact id has orphaned share state")
  | Some artifact, (Guard_absent | Guard_active | Guard_pending _) ->
    let* () = recover_pending_share ~base_path ~id ~artifact |> map_error in
    let* _ = load_share ~base_path ~id |> map_error in
    let* guard = read_share_guard ~base_path ~id |> map_error in
    (match guard with
     | Guard_absent -> Ok ()
     | Guard_pending _ -> Error (Unavailable "artifact share migration requires recovery")
     | Guard_active ->
       (* A preceding active-guard rename may have returned an fsync error.
          Rewriting it durably also settles the directory before publication. *)
       match durable_metadata_save ~ownership_root:base_path (share_guard_path ~base_path id) (active_guard_json id) with
       | Ok () -> Ok ()
       | Error error -> Error (Unavailable (Keeper_fs.durable_write_error_to_string error)))

let publish ~base_path ~author (request : request) =
  if String.trim author = "" || not (String.is_valid_utf_8 author)
  then Error (Invalid "author must be a nonblank UTF-8 string")
  else if String.length request.content > Tool_blob_store.max_served_bytes
  then Error (Invalid "artifact exceeds the HTTP artifact body limit")
  else protect (fun () ->
    let dir = root ~base_path in
    let* _ = directory_entries ~base_path in
    let* () = match Keeper_fs_durable_directory.ensure
      ~before_prepare:(fun () -> ()) ~before_directory_fsync:(fun _ -> ())
      ~ownership_root:base_path dir with
      | Ok _ -> Ok ()
      | Error failure ->
        let failure = match failure with
          | Keeper_fs_durable_directory.Directory_chain_failed error ->
            Keeper_fs.Directory_chain_failed error
          | Keeper_fs_durable_directory.Operation_failed (exn, _) ->
            Keeper_fs.Operation_failed (Printexc.to_string exn) in
        Error (Unavailable (Keeper_fs.durable_write_error_to_string
          { Keeper_fs.renamed = false; stage = Keeper_fs.Directory_prepare; failure })) in
    let* _ = directory_entries ~base_path in
    let id = match request.update with
      | Create -> fresh_id ()
      | Revise { id; _ } -> id in
    let* () = if valid_id id then Ok () else Error (Invalid invalid_id_message) in
    match File_lock_eio.with_durable_lock_observed
      ~lock_path:(lock_path ~base_path id) (fun () ->
        let* previous = match request.update with
          | Create ->
            (match load ~base_path id with
             | Error Missing ->
               let* () = settle_share_before_publish ~base_path ~id None in
               Ok []
             | Ok _ -> Error (Unavailable "generated artifact id already exists")
             | Error ((Invalid _ | Conflict _ | Unavailable _ | Commit_uncertain _) as error) -> Error error)
          | Revise { expected_revision; _ } ->
            let* artifact = load ~base_path id in
            let* () = settle_share_before_publish ~base_path ~id (Some artifact) in
            let actual = List.length artifact.revisions in
            if actual <> expected_revision then Error (Conflict { expected = expected_revision; actual })
            else Ok artifact.revisions in
        let body = Tool_blob_store.put_durable (Tool_blob_store.create ~base_path)
          ~bytes:request.content ~mime:(media_type request.format) in
        let previous_task_id, previous_goal_id = match previous with
          | [] -> None, None
          | (prior : revision) :: _ -> prior.task_id, prior.goal_id in
        let resolve_link change previous = match change with
          | Unspecified -> previous
          | Clear -> None
          | Set value -> Some value in
        let task_id = resolve_link request.task_id previous_task_id
        and goal_id = resolve_link request.goal_id previous_goal_id in
        let revision =
          { revision = List.length previous + 1; title = request.title
          ; summary = request.summary; format = request.format; author
          ; created_at = Types_core.now_iso (); body
          ; task_id; goal_id } in
        let artifact = { id; revisions = revision :: previous } in
        match durable_metadata_save ~ownership_root:base_path
          (path ~base_path id) (Published_artifact.to_json artifact) with
        | Ok () -> Ok (artifact, revision)
        | Error error ->
          let message = Keeper_fs.durable_write_error_to_string error in
          Error (if error.renamed then Commit_uncertain { id; revision = revision.revision; message } else Unavailable message)) with
    | File_lock_eio.Lock_not_acquired error ->
      Error (Unavailable (File_lock_eio.durable_lock_error_to_string error))
    | File_lock_eio.Body_completed { value; release_error = None } -> value
    | File_lock_eio.Body_completed { value; release_error = Some error } ->
      Log.Misc.error "artifact publication lock release: %s"
        (File_lock_eio.durable_lock_error_to_string error);
      value)

let is_shared ~base_path ~id =
  read_share ~base_path ~id
  |> Result.map (fun (snapshot : Share.snapshot) -> snapshot.shared)
  |> Result.map_error share_error_to_artifact_error

let set_shared ~base_path ~id ~shared =
  let* snapshot = read_share ~base_path ~id |> Result.map_error share_error_to_artifact_error in
  let* artifact = load ~base_path id in
  let* latest = match artifact.revisions with
    | latest :: _ -> Ok latest
    | [] -> Error (Unavailable "artifact has no revision") in
  let request : Share.request =
    { operation_id = Random_id.uuid_v7 (); expected_version = snapshot.version; requested = shared;
      expected_artifact_revision = latest.revision; expected_artifact_sha256 = latest.body.sha256 } in
  let* receipt = change_share ~base_path ~id request |> Result.map_error share_error_to_artifact_error in
  match receipt.Share.outcome with
    | Share.Applied state -> Ok state.shared
    | Share.Conflict _ -> Error (Unavailable "share version changed; reread before retrying")

module For_testing = struct
  let read_with_share_after_select = read_with_share_after_select
  let change_share_before_stage ~before_stage ~base_path ~id request =
    let save ~ownership_root path json =
      observed_save ~ownership_root (fun () ->
        Keeper_fs.For_testing.save_json_durable_atomic ~before_stage ~ownership_root path json) in
    change_share_with_save ~save ~base_path ~id request
end
