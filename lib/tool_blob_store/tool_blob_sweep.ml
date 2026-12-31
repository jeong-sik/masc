module Digest_set = Set.Make (Agent_core_sha256)

type report =
  { scan_started_at : float
  ; scan_seconds : float
  ; live_digests : int
  ; blobs : int
  ; unreferenced : int
  ; unused : int
  ; unused_bytes : int
  ; unstatable : int
  ; unclassified : string list
  ; foreign_files : string list
  ; malformed_warnings : Tool_blob_maintenance.malformed_reference_warning list
  }

type error =
  | Scan_failed of Tool_blob_maintenance.error
  | Listing_failed of Tool_blob_store.list_error
  | Marker_failed of
      { path : string
      ; detail : string
      }

let error_to_string = function
  | Scan_failed error -> "durable reference scan: " ^ Tool_blob_maintenance.error_to_string error
  | Listing_failed { path; reason } -> Printf.sprintf "blob listing path=%s: %s" path reason
  | Marker_failed { path; detail } -> Printf.sprintf "scan marker path=%s: %s" path detail
;;

let report_to_string report =
  Printf.sprintf
    "scan_seconds=%.1f live_digests=%d blobs=%d unreferenced=%d unused=%d \
     unused_bytes=%d unstatable=%d unclassified=%d foreign_files=%d \
     malformed_warnings=%d"
    report.scan_seconds
    report.live_digests
    report.blobs
    report.unreferenced
    report.unused
    report.unused_bytes
    report.unstatable
    (List.length report.unclassified)
    (List.length report.foreign_files)
    (List.length report.malformed_warnings)
;;

let maintenance_dir ~base_path =
  Filename.concat (Common.masc_dir_from_base_path ~base_path) Tool_blob_maintenance.dirname
;;

let marker_path ~base_path = Filename.concat (maintenance_dir ~base_path) "scan-opened"

(* {1 Schedule} *)

type schedule =
  | Due
  | Next_at of float

let marker_mtime ~base_path =
  let path = marker_path ~base_path in
  match Unix.lstat path with
  | { Unix.st_kind = Unix.S_REG; st_mtime; _ } -> Ok (Some st_mtime)
  | { Unix.st_kind = (Unix.S_DIR | Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK) as kind; _ } ->
    Error (Marker_failed { path; detail = "not a regular file: " ^ Fs_compat.file_kind_to_string kind })
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok None
  | exception Unix.Unix_error (code, fn, arg) ->
    Error (Marker_failed { path; detail = Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code) })
;;

let schedule ~base_path ~now =
  match marker_mtime ~base_path with
  | Error _ as error -> error
  | Ok None -> Ok Due
  | Ok (Some opened_at) ->
    let next = opened_at +. Masc_time_constants.day in
    if now >= next then Ok Due else Ok (Next_at next)
;;

let ensure_maintenance_dir ~base_path ~on_error =
  let dir = maintenance_dir ~base_path in
  let inspect () =
    match Fs_compat.inspect_owned_directory_chain ~ownership_root:base_path dir with
    | Ok observation -> Ok observation
    | Error rejection ->
      Error (on_error (Fs_compat.owned_directory_chain_rejection_to_string rejection))
  in
  match inspect () with
  | Error _ as error -> error
  | Ok (Fs_compat.Owned_directory _) -> Ok ()
  | Ok Fs_compat.Owned_directory_missing ->
    (match Fs_compat.mkdir_p dir with
     | () ->
       (match inspect () with
        | Error _ as error -> error
        | Ok (Fs_compat.Owned_directory _) -> Ok ()
        | Ok Fs_compat.Owned_directory_missing -> Error (on_error "directory was not created"))
     | exception Unix.Unix_error (code, fn, arg) ->
       Error (on_error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code)))
     | exception Sys_error detail -> Error (on_error detail))
;;

(* The marker is replaced, never rewritten in place, so its mtime is the
   instant this scan opened as the filesystem records it. *)
let open_scan ~base_path =
  let path = marker_path ~base_path in
  let on_error detail = Marker_failed { path; detail } in
  let open Result.Syntax in
  let* () = ensure_maintenance_dir ~base_path ~on_error in
  let* () =
    match Fs_compat.save_file_atomic_strict path "" with
    | Ok () -> Ok ()
    | Error detail -> Error (on_error detail)
  in
  match marker_mtime ~base_path with
  | Error _ as error -> error
  | Ok None -> Error (on_error "marker disappeared after it was written")
  | Ok (Some opened_at) -> Ok opened_at
;;

(* {1 Scan} *)

let has_unpinnable_warning warnings =
  List.exists
    (function
      | Tool_blob_maintenance.Unpinnable_malformed_blob_ref _ -> true
      | Tool_blob_maintenance.Pinned_legacy_blob_ref _
      | Tool_blob_maintenance.Names_no_stored_blob _ -> false)
    warnings
;;

type unused =
  { store : Tool_blob_store.t
  ; since : float
  ; digests : Agent_core_sha256.t list
  }

type tally =
  { unreferenced_count : int
  ; unused_digests : Agent_core_sha256.t list
  ; unused_count : int
  ; bytes_total : int
  ; unstatable_count : int
  }

let tally_unused ~store ~live ~since blobs =
  List.fold_left
    (fun tally sha256 ->
       if Digest_set.mem sha256 live
       then tally
       else (
         let tally = { tally with unreferenced_count = tally.unreferenced_count + 1 } in
         match Tool_blob_store.blob_status store ~sha256 with
         | Tool_blob_store.Present { bytes; modified_at }
           when Tool_blob_store.is_unused ~since ~modified_at ->
           { tally with
             unused_digests = sha256 :: tally.unused_digests
           ; unused_count = tally.unused_count + 1
           ; bytes_total = tally.bytes_total + bytes
           }
         | Tool_blob_store.Present _ | Tool_blob_store.Absent -> tally
         | Tool_blob_store.Not_regular _ | Tool_blob_store.Stat_failed _ ->
           { tally with unstatable_count = tally.unstatable_count + 1 }))
    { unreferenced_count = 0
    ; unused_digests = []
    ; unused_count = 0
    ; bytes_total = 0
    ; unstatable_count = 0
    }
    blobs
;;

let scan ~unused_seconds ~base_path ~scope =
  let open Result.Syntax in
  let store = Tool_blob_store.create ~base_path in
  (* The marker comes first: a scan that fails still counts as opened, so
     {!schedule} waits a day before the next attempt. *)
  let* scan_started_at = open_scan ~base_path in
  (* NDT-OK: scan duration is an operator measurement, not a decision. *)
  let clock_started = Unix.gettimeofday () in
  (* The listing puts back what an interrupted deletion set aside, so it comes
     before the records: one of them may name such a file as its manifest, and
     what the manifest names is read from the file. *)
  let* blobs =
    Result.map_error
      (fun error -> Listing_failed error)
      (Tool_blob_store.list_all_putting_back store)
  in
  let* live_references, malformed_warnings =
    Result.map_error
      (fun error -> Scan_failed error)
      (Tool_blob_maintenance.live_references_resilient ~base_path ~scope)
  in
  (* An entry no rule classifies is a place the scan does not read. *)
  let* unclassified =
    Result.map_error
      (fun error -> Scan_failed error)
      (Tool_blob_maintenance.unclassified_entries ~base_path scope)
  in
  let live =
    Tool_blob_maintenance.fold_live_sha256
      live_references
      ~init:Digest_set.empty
      ~f:(fun live sha256 -> Digest_set.add sha256 live)
  in
  (* The mtime can be this much older than the last use. *)
  let since =
    scan_started_at -. unused_seconds -. Tool_blob_store.use_resolution_seconds
  in
  let tally = tally_unused ~store ~live ~since blobs in
  let saw_every_reference =
    unclassified = [] && not (has_unpinnable_warning malformed_warnings)
  in
  Ok
    ( { scan_started_at
      ; scan_seconds = Unix.gettimeofday () -. clock_started
      ; live_digests = Digest_set.cardinal live
      ; blobs = List.length blobs
      ; unreferenced = tally.unreferenced_count
      ; unused = tally.unused_count
      ; unused_bytes = tally.bytes_total
      ; unstatable = tally.unstatable_count
      ; unclassified = List.map Tool_blob_maintenance.unclassified_entry_to_string unclassified
      ; foreign_files = Tool_blob_maintenance.foreign_files live_references
      ; malformed_warnings
      }
    , { store; since; digests = (if saw_every_reference then tally.unused_digests else []) } )
;;

(* {1 Deletion} *)

type deletion =
  { deleted : int
  ; deleted_bytes : int
  ; kept : int
  ; failures : int
  ; first_failure : Tool_blob_store.delete_error option
  }

let nothing_deleted =
  { deleted = 0; deleted_bytes = 0; kept = 0; failures = 0; first_failure = None }
;;

let add_deletion left right =
  { deleted = left.deleted + right.deleted
  ; deleted_bytes = left.deleted_bytes + right.deleted_bytes
  ; kept = left.kept + right.kept
  ; failures = left.failures + right.failures
  ; first_failure =
      (match left.first_failure with
       | Some _ as first -> first
       | None -> right.first_failure)
  }
;;

let deletion_to_string deletion =
  Printf.sprintf
    "deleted=%d deleted_bytes=%d kept=%d failures=%d%s"
    deletion.deleted
    deletion.deleted_bytes
    deletion.kept
    deletion.failures
    (match deletion.first_failure with
     | None -> ""
     | Some { Tool_blob_store.path; reason; sha256 = _ } ->
       Printf.sprintf " first_failure path=%s: %s" path reason)
;;

let delete_batch ~store ~since batch =
  List.fold_left
    (fun total sha256 ->
       match Tool_blob_store.delete_unused store ~sha256 ~unused_since:since with
       | Ok (Tool_blob_store.Deleted { bytes }) ->
         { total with
           deleted = total.deleted + 1
         ; deleted_bytes = total.deleted_bytes + bytes
         }
       | Ok Tool_blob_store.Kept -> { total with kept = total.kept + 1 }
       | Error failure ->
         add_deletion total { nothing_deleted with failures = 1; first_failure = Some failure })
    nothing_deleted
    batch
;;

(* Files one thunk handles. The server cannot stop inside one, so this bounds
   how long a shutdown waits for the sweep. *)
let batch_size = 1_000

let delete { store; since; digests } =
  Seq.unfold
    (function
      | [] -> None
      | rest ->
        Some
          ( (fun () -> delete_batch ~store ~since (List.take batch_size rest))
          , List.drop batch_size rest ))
    digests
;;

(* A text names an attachment as a canonical [att_<64hex>] anywhere, or by the
   bare [/api/v1/media/<64hex>] or [![[media:<64hex>]]] form. The wiki lint
   accepts the bare forms and the media route serves them from
   [Attachment_store] first. *)
let names_an_attachment text =
  (not (Digest_set.is_empty (Attachment_store.referenced_sha256_of_json_text text)))
  || not (List.is_empty (Media_ref_scan.extract_bare_media_digests text))
;;

let names_stored_bytes ~base_path ~path json =
  Tool_blob_maintenance.names_a_blob ~base_path ~path json
  || names_an_attachment (Yojson.Safe.to_string json)
;;
