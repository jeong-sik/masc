module String_set = Set_util.StringSet
module Digest_set = Set.Make (Agent_core_sha256)

type previous_now_live =
  { rewritten : int
  ; read_only : int
  ; untouched : int
  }

type previous_comparison =
  { previous_deletable : int
  ; previous_deletable_read : int
  ; now_live : previous_now_live
  }

type previous =
  | No_previous_record
  | Previous_record_invalid of
      { line : int
      ; detail : string
      }
  | Compared_with_previous of previous_comparison

type attachment_sweep_report =
  { total_blobs : int
  ; live_blobs : int
  ; unreferenced_blobs : int
  ; deleted : int
  ; retained_within_grace : int
  ; delete_failures : int
  ; blocked_by_unclassified : bool
  }

type report =
  { scan_started_at : float
  ; scan_seconds : float
  ; live_digests : int
  ; blobs : int
  ; candidates : int
  ; deletable : int
  ; deletable_bytes : int
  ; deleted : int
  ; deleted_bytes : int
  ; delete_failures : int
  ; unstatable : int
  ; unclassified : string list
  ; foreign_files : string list
  ; malformed_warnings : Tool_blob_maintenance.malformed_reference_warning list
  ; previous : previous
  ; touches : Tool_blob_store.touch_counts
  ; attachment_sweep : (attachment_sweep_report, string) result option
  }

type error =
  | Scan_failed of Tool_blob_maintenance.error
  | Listing_failed of Tool_blob_store.list_error
  | Record_unreadable of
      { path : string
      ; detail : string
      }
  | Record_write_failed of
      { path : string
      ; detail : string
      ; deleted : int
      ; deleted_bytes : int
      ; delete_failures : int
      }
  | Marker_failed of
      { path : string
      ; detail : string
      }

let error_to_string = function
  | Scan_failed error -> "durable reference scan: " ^ Tool_blob_maintenance.error_to_string error
  | Listing_failed { path; reason } -> Printf.sprintf "blob listing path=%s: %s" path reason
  | Record_unreadable { path; detail } ->
    Printf.sprintf "candidate record unreadable path=%s: %s" path detail
  | Record_write_failed { path; detail; deleted; deleted_bytes; delete_failures } ->
    if deleted > 0 || delete_failures > 0
    then
      Printf.sprintf
        "candidate record write path=%s (after deleted=%d deleted_bytes=%d delete_failures=%d): %s"
        path
        deleted
        deleted_bytes
        delete_failures
        detail
    else Printf.sprintf "candidate record write path=%s: %s" path detail
  | Marker_failed { path; detail } -> Printf.sprintf "scan marker path=%s: %s" path detail
;;

let report_to_string report =
  let previous =
    match report.previous with
    | No_previous_record -> "previous=none"
    | Previous_record_invalid { line; detail } ->
      Printf.sprintf "previous=invalid line=%d detail=%S" line detail
    | Compared_with_previous previous ->
      Printf.sprintf
        "previous_deletable=%d previous_deletable_read=%d now_live_rewritten=%d \
         now_live_read_only=%d now_live_untouched=%d"
        previous.previous_deletable
        previous.previous_deletable_read
        previous.now_live.rewritten
        previous.now_live.read_only
        previous.now_live.untouched
  in
  let attachment_suffix =
    match report.attachment_sweep with
    | None -> ""
    | Some (Ok att) ->
      Printf.sprintf
        " attachments_total=%d attachments_deleted=%d attachments_retained_grace=%d \
         attachments_delete_failures=%d attachments_blocked_unclassified=%b"
        att.total_blobs
        att.deleted
        att.retained_within_grace
        att.delete_failures
        att.blocked_by_unclassified
    | Some (Error detail) -> Printf.sprintf " attachments_sweep_error=%S" detail
  in
  Printf.sprintf
    "scan_seconds=%.1f live_digests=%d blobs=%d candidates=%d deletable=%d \
     deletable_bytes=%d deleted=%d deleted_bytes=%d delete_failures=%d \
     unstatable=%d unclassified=%d foreign_files=%d malformed_warnings=%d %s \
     touched_current=%d touched_previous=%d touched_current_evicted=%b \
     touched_previous_evicted=%b%s"
    report.scan_seconds
    report.live_digests
    report.blobs
    report.candidates
    report.deletable
    report.deletable_bytes
    report.deleted
    report.deleted_bytes
    report.delete_failures
    report.unstatable
    (List.length report.unclassified)
    (List.length report.foreign_files)
    (List.length report.malformed_warnings)
    previous
    report.touches.Tool_blob_store.current_addresses
    report.touches.previous_addresses
    report.touches.current_evicted
    report.touches.previous_evicted
    attachment_suffix
;;

let maintenance_dir ~base_path =
  Filename.concat (Common.masc_dir_from_base_path ~base_path) Tool_blob_maintenance.dirname
;;

let record_path ~base_path = Filename.concat (maintenance_dir ~base_path) "candidates-v2"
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

(* {1 Candidate record} *)

type record =
  { recorded_scan_started_at : float
  ; recorded_candidates : Digest_set.t
  ; recorded_deletable : Digest_set.t
  }

let header_json
      ~scan_started_at
      ~candidates
      ~deletable
      ~untouched_live
      ~unclassified
      ~current_evicted
      ~previous_evicted
  =
  `Assoc
    [ "schema_version", `Int 2
    ; "scan_started_at", `Float scan_started_at
    ; "candidates", `Int candidates
    ; "deletable", `Int deletable
    ; "untouched_live", `Int untouched_live
    ; "unclassified", `List (List.map (fun name -> `String name) unclassified)
    ; "current_evicted", `Bool current_evicted
    ; "previous_evicted", `Bool previous_evicted
    ]
;;

type header =
  { scan_started_at : float
  ; candidates : int
  ; deletable : int
  ; untouched_live : int
  ; unclassified : int
  ; current_evicted : bool
  ; previous_evicted : bool
  }

let unclassified_names names =
  List.fold_left
    (fun count name ->
       match count with
       | None -> None
       | Some count ->
         (match name with
          | `String _ -> Some (count + 1)
          | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `Assoc _ | `List _ -> None))
    (Some 0)
    names
;;

(* Only the full header parses. The pre-eviction legacy header (eviction
   marks absent) used to decode with both evicted marks assumed false, which let a record that
   may have carried eviction touches name deletable digests past the
   evicted-record guard in [parse_record]. It now fails as an invalid
   record (reported and replaced; deletion needs two consecutive scans,
   so starting over deletes nothing). *)
let header_of_json = function
  | `Assoc
      [ "schema_version", `Int 2
      ; "scan_started_at", `Float scan_started_at
      ; "candidates", `Int candidates
      ; "deletable", `Int deletable
      ; "untouched_live", `Int untouched_live
      ; "unclassified", `List names
      ; "current_evicted", `Bool current_evicted
      ; "previous_evicted", `Bool previous_evicted
      ] ->
    (match unclassified_names names with
     | Some unclassified ->
       Some
         { scan_started_at
         ; candidates
         ; deletable
         ; untouched_live
         ; unclassified
         ; current_evicted
         ; previous_evicted
         }
     | None -> None)
  | _ -> None
;;

type line_kind =
  | Candidate
  | Deletable
  | Untouched_live

let line_kind_of_tag = function
  | 'c' -> Some Candidate
  | 'd' -> Some Deletable
  | 'u' -> Some Untouched_live
  | _ -> None
;;

let tag_of_line_kind = function
  | Candidate -> 'c'
  | Deletable -> 'd'
  | Untouched_live -> 'u'
;;

(* One digest line is a tag, a space and 64 hex digits. *)
let digest_line_length = 66

type tally =
  { candidate_lines : Digest_set.t
  ; deletable_lines : Digest_set.t
  ; untouched_lines : int
  }

let add_line kind sha256 tally =
  match kind with
  | Candidate -> { tally with candidate_lines = Digest_set.add sha256 tally.candidate_lines }
  | Deletable -> { tally with deletable_lines = Digest_set.add sha256 tally.deletable_lines }
  | Untouched_live -> { tally with untouched_lines = tally.untouched_lines + 1 }
;;

type invalid_record =
  { invalid_line : int
  ; invalid_detail : string
  }

let parse_record payload =
  let invalid line detail = Error { invalid_line = line; invalid_detail = detail } in
  let length = String.length payload in
  let line_end start =
    match String.index_from_opt payload start '\n' with
    | Some stop -> stop
    | None -> length
  in
  let header_end = line_end 0 in
  match
    try header_of_json (Yojson.Safe.from_string (String.sub payload 0 header_end)) with
    | Yojson.Json_error _ -> None
  with
  | None -> invalid 1 "expected the schema_version 2 header"
  | Some header ->
    let rec lines tally ~line ~start =
      if start >= length
      then Ok tally
      else (
        let stop = line_end start in
        if stop - start <> digest_line_length || payload.[start + 1] <> ' '
        then invalid line "expected a tag, a space and a sha256"
        else (
          let sha256 = String.sub payload (start + 2) (digest_line_length - 2) in
          match line_kind_of_tag payload.[start] with
          | None -> invalid line "unknown line tag"
          | Some kind ->
            (match Agent_core_sha256.of_hex sha256 with
             | Error error -> invalid line (Agent_core_sha256.hex_error_to_string error)
             | Ok sha256 -> lines (add_line kind sha256 tally) ~line:(line + 1) ~start:(stop + 1))))
    in
    let empty =
      { candidate_lines = Digest_set.empty; deletable_lines = Digest_set.empty; untouched_lines = 0 }
    in
    (match lines empty ~line:2 ~start:(header_end + 1) with
     | Error _ as error -> error
     | Ok tally ->
       if Digest_set.cardinal tally.candidate_lines <> header.candidates
          || Digest_set.cardinal tally.deletable_lines <> header.deletable
          || tally.untouched_lines <> header.untouched_live
       then invalid 1 "header counts do not match the lines"
       else if not (Digest_set.subset tally.deletable_lines tally.candidate_lines)
       then invalid 1 "a deletable digest is not a candidate"
       else if header.unclassified > 0 && header.deletable > 0
       then invalid 1 "a record with unclassified entries names deletable digests"
       else if (header.current_evicted || header.previous_evicted) && header.deletable > 0
       then invalid 1 "a record with evicted touch marks names deletable digests"
       else
         Ok
           { recorded_scan_started_at = header.scan_started_at
           ; recorded_candidates = tally.candidate_lines
           ; recorded_deletable = tally.deletable_lines
           })
;;

type loaded_record =
  | Record_absent
  | Record_unparsable of invalid_record
  | Record_loaded of record

(* A record that does not parse was not written by a completed scan of this
   format. It is reported and replaced, never compared: deletion needs two
   consecutive recorded scans, so starting over deletes nothing. *)
let load_record ~base_path =
  let path = record_path ~base_path in
  match Fs_compat.load_owned_regular_file ~ownership_root:base_path path with
  | Ok None -> Ok Record_absent
  | Ok (Some payload) ->
    (match parse_record payload with
     | Ok record -> Ok (Record_loaded record)
     | Error invalid -> Ok (Record_unparsable invalid))
  | Error error ->
    Error
      (Record_unreadable { path; detail = Fs_compat.owned_regular_file_read_error_to_string error })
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

let write_record
      ~base_path
      ~scan_started_at
      ~candidates
      ~deletable
      ~untouched_live
      ~unclassified
      ~current_evicted
      ~previous_evicted
      ~deleted
      ~deleted_bytes
      ~delete_failures
  =
  let path = record_path ~base_path in
  let on_error detail =
    Record_write_failed { path; detail; deleted; deleted_bytes; delete_failures }
  in
  let open Result.Syntax in
  let* () = ensure_maintenance_dir ~base_path ~on_error in
  let buffer =
    Buffer.create
      ((Digest_set.cardinal candidates + Digest_set.cardinal deletable + Digest_set.cardinal untouched_live + 1)
       * (digest_line_length + 1))
  in
  Buffer.add_string
    buffer
    (Yojson.Safe.to_string
       (header_json
          ~scan_started_at
          ~candidates:(Digest_set.cardinal candidates)
          ~deletable:(Digest_set.cardinal deletable)
          ~untouched_live:(Digest_set.cardinal untouched_live)
          ~unclassified
          ~current_evicted
          ~previous_evicted));
  Buffer.add_char buffer '\n';
  let add kind set =
    Digest_set.iter
      (fun sha256 ->
         Buffer.add_char buffer (tag_of_line_kind kind);
         Buffer.add_char buffer ' ';
         Buffer.add_string buffer (Agent_core_sha256.to_hex sha256);
         Buffer.add_char buffer '\n')
      set
  in
  add Candidate candidates;
  add Deletable deletable;
  add Untouched_live untouched_live;
  match Fs_compat.save_file_atomic_strict path (Buffer.contents buffer) with
  | Ok () -> Ok ()
  | Error detail -> Error (on_error detail)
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

type deletable_tally =
  { deletable_set : Digest_set.t
  ; bytes : int
  ; unstatable_count : int
  }

(* Candidates of both scans, minus this process's marks,
   minus files written since the previous scan opened, and (when [min_age_seconds > 0.0])
   minus files newer than [scan_started_at -. min_age_seconds]. *)
let deletable_now ~store ~touches ~(previous : record) ~scan_started_at ~min_age_seconds ~candidates =
  let age_cutoff = scan_started_at -. min_age_seconds in
  Digest_set.fold
    (fun sha256 tally ->
       match Tool_blob_store.touch_of touches ~sha256 with
       | Some _ -> tally
       | None ->
         (match Tool_blob_store.blob_status store ~sha256 with
          | Tool_blob_store.Present { bytes; modified_at }
            when modified_at < previous.recorded_scan_started_at
                 && (min_age_seconds <= 0.0 || modified_at <= age_cutoff) ->
            { tally with deletable_set = Digest_set.add sha256 tally.deletable_set
            ; bytes = tally.bytes + bytes }
          | Tool_blob_store.Present _ | Tool_blob_store.Absent -> tally
          | Tool_blob_store.Not_regular _ | Tool_blob_store.Stat_failed _ ->
            { tally with unstatable_count = tally.unstatable_count + 1 }))
    (Digest_set.inter previous.recorded_candidates candidates)
    { deletable_set = Digest_set.empty; bytes = 0; unstatable_count = 0 }
;;

type now_live_class =
  | Rewritten
  | Read_only
  | Untouched

(* What would have happened to a blob that a deleting sweep removed at the
   end of the previous scan, now that a durable consumer references it. *)
let classify_now_live ~store ~touches ~(previous : record) sha256 =
  let written_since =
    match Tool_blob_store.blob_status store ~sha256 with
    | Tool_blob_store.Present { modified_at; bytes = _ } ->
      modified_at >= previous.recorded_scan_started_at
    | Tool_blob_store.Absent | Tool_blob_store.Not_regular _ | Tool_blob_store.Stat_failed _ ->
      false
  in
  match Tool_blob_store.touch_of touches ~sha256 with
  | None -> if written_since then Rewritten else Untouched
  | Some (mark : Tool_blob_store.touch) ->
    if mark.put || written_since then Rewritten
    else if mark.read then Read_only
    else Untouched
;;

let compare_previous ~store ~touches ~(previous : record) ~live =
  let now_live, untouched =
    Digest_set.fold
      (fun sha256 ((counts : previous_now_live), untouched) ->
         match classify_now_live ~store ~touches ~previous sha256 with
         | Rewritten -> { counts with rewritten = counts.rewritten + 1 }, untouched
         | Read_only -> { counts with read_only = counts.read_only + 1 }, untouched
         | Untouched ->
           { counts with untouched = counts.untouched + 1 }, Digest_set.add sha256 untouched)
      (Digest_set.inter previous.recorded_deletable live)
      ({ rewritten = 0; read_only = 0; untouched = 0 }, Digest_set.empty)
  in
  let previous_deletable_read =
    Digest_set.fold
      (fun sha256 count ->
         match Tool_blob_store.touch_of touches ~sha256 with
         | Some (mark : Tool_blob_store.touch) -> if mark.read then count + 1 else count
         | None -> count)
      previous.recorded_deletable
      0
  in
  ( { previous_deletable = Digest_set.cardinal previous.recorded_deletable
    ; previous_deletable_read
    ; now_live
    }
  , untouched )
;;

let has_unpinnable_warning warnings =
  List.exists
    (function
      | Tool_blob_maintenance.Unpinnable_malformed_blob_ref _ -> true
      | Tool_blob_maintenance.Pinned_legacy_blob_ref _ -> false)
    warnings
;;

type reclaim_tally =
  { removed : Digest_set.t
  ; deleted_count : int
  ; deleted_bytes : int
  ; delete_failures : int
  }

let reclaim_confirmed_deletable
      ~store
      ~(previous : record)
      ~scan_started_at
      ~min_age_seconds
      deletable_set
  =
  let age_cutoff = scan_started_at -. min_age_seconds in
  let rec loop tally = function
    | [] -> tally
    | sha256 :: rest ->
      (* Re-check the touch ledger (including overflow flags) and file mtime
         immediately before unlinking so a concurrent put/fetch or touch-ledger
         eviction arriving during the scan never deletes a live blob. *)
      (match Tool_blob_store.probe_touch ~sha256 with
       | Tool_blob_store.Ledger_evicted -> tally
       | Tool_blob_store.Touched _ -> loop tally rest
       | Tool_blob_store.Untouched ->
         let next_tally =
           match Tool_blob_store.blob_status store ~sha256 with
           | Tool_blob_store.Present { bytes; modified_at }
             when modified_at < previous.recorded_scan_started_at
                  && (min_age_seconds <= 0.0 || modified_at <= age_cutoff) ->
             (match Tool_blob_store.delete store ~sha256 with
              | Ok true ->
                { tally with
                  removed = Digest_set.add sha256 tally.removed
                ; deleted_count = tally.deleted_count + 1
                ; deleted_bytes = tally.deleted_bytes + bytes
                }
              | Ok false ->
                { tally with removed = Digest_set.add sha256 tally.removed }
              | Error _ ->
                { tally with delete_failures = tally.delete_failures + 1 })
           | Tool_blob_store.Present _
           | Tool_blob_store.Absent
           | Tool_blob_store.Not_regular _
           | Tool_blob_store.Stat_failed _ -> tally
         in
         loop next_tally rest)
  in
  loop
    { removed = Digest_set.empty; deleted_count = 0; deleted_bytes = 0; delete_failures = 0 }
    (Digest_set.elements deletable_set)
;;

let scan_internal ~reclaim_mode ~min_age_seconds ~base_path ~scope =
  let open Result.Syntax in
  let store = Tool_blob_store.create ~base_path in
  (* The marker comes first: a scan that cannot read its previous record still
     counts as opened, so {!schedule} waits a day before the next attempt. *)
  let* scan_started_at = open_scan ~base_path in
  let* previous = load_record ~base_path in
  (* NDT-OK: scan duration is an operator measurement, not a decision. *)
  let clock_started = Unix.gettimeofday () in
  let* live_references, malformed_warnings =
    Result.map_error
      (fun error -> Scan_failed error)
      (Tool_blob_maintenance.live_references_resilient ~base_path ~scope)
  in
  (* An entry no rule classifies is a place the scan does not read. The scan
     still records, but names nothing deletable. *)
  let* unclassified =
    Result.map_error
      (fun error -> Scan_failed error)
      (Tool_blob_maintenance.unclassified_entries ~base_path scope)
  in
  let unclassified = List.map Tool_blob_maintenance.unclassified_entry_to_string unclassified in
  let live =
    Tool_blob_maintenance.fold_live_sha256
      live_references
      ~init:Digest_set.empty
      ~f:(fun live sha256 -> Digest_set.add sha256 live)
  in
  let* blobs =
    Result.map_error (fun error -> Listing_failed error) (Tool_blob_store.list_all store)
  in
  let blob_count, candidates =
    List.fold_left
      (fun (count, candidates) sha256 ->
         ( count + 1
         , if Digest_set.mem sha256 live then candidates else Digest_set.add sha256 candidates ))
      (0, Digest_set.empty)
      blobs
  in
  let touches = Tool_blob_store.observe_touches () in
  let touch_counts = Tool_blob_store.touch_counts touches in
  let nothing_deletable = { deletable_set = Digest_set.empty; bytes = 0; unstatable_count = 0 } in
  let deletion_allowed =
    unclassified = []
    && not (has_unpinnable_warning malformed_warnings)
    && not touch_counts.current_evicted
    && not touch_counts.previous_evicted
  in
  let deletable, comparison, untouched_live, loaded_previous =
    match previous with
    | Record_absent -> nothing_deletable, No_previous_record, Digest_set.empty, None
    | Record_unparsable { invalid_line; invalid_detail } ->
      ( nothing_deletable
      , Previous_record_invalid { line = invalid_line; detail = invalid_detail }
      , Digest_set.empty
      , None )
    | Record_loaded previous ->
      let comparison, untouched = compare_previous ~store ~touches ~previous ~live in
      ( (if deletion_allowed
         then
           deletable_now
             ~store
             ~touches
             ~previous
             ~scan_started_at
             ~min_age_seconds
             ~candidates
         else nothing_deletable)
      , Compared_with_previous comparison
      , untouched
      , Some previous )
  in
  let reclaimed =
    if reclaim_mode && deletion_allowed
    then
      match loaded_previous with
      | Some previous ->
        reclaim_confirmed_deletable
          ~store
          ~previous
          ~scan_started_at
          ~min_age_seconds
          deletable.deletable_set
      | None ->
        { removed = Digest_set.empty; deleted_count = 0; deleted_bytes = 0; delete_failures = 0 }
    else
      { removed = Digest_set.empty; deleted_count = 0; deleted_bytes = 0; delete_failures = 0 }
  in
  let recorded_candidates = Digest_set.diff candidates reclaimed.removed in
  let recorded_deletable = Digest_set.diff deletable.deletable_set reclaimed.removed in
  let* () =
    write_record
      ~base_path
      ~scan_started_at
      ~candidates:recorded_candidates
      ~deletable:recorded_deletable
      ~untouched_live
      ~unclassified
      ~current_evicted:touch_counts.current_evicted
      ~previous_evicted:touch_counts.previous_evicted
      ~deleted:reclaimed.deleted_count
      ~deleted_bytes:reclaimed.deleted_bytes
      ~delete_failures:reclaimed.delete_failures
  in
  Tool_blob_store.rotate_touches ();
  Ok
    { scan_started_at
    ; scan_seconds = Unix.gettimeofday () -. clock_started
    ; live_digests = Digest_set.cardinal live
    ; blobs = blob_count
    ; candidates = Digest_set.cardinal recorded_candidates
    ; deletable = Digest_set.cardinal deletable.deletable_set
    ; deletable_bytes = deletable.bytes
    ; deleted = reclaimed.deleted_count
    ; deleted_bytes = reclaimed.deleted_bytes
    ; delete_failures = reclaimed.delete_failures
    ; unstatable = deletable.unstatable_count
    ; unclassified
    ; foreign_files = Tool_blob_maintenance.foreign_files live_references
    ; malformed_warnings
    ; previous = comparison
    ; touches = touch_counts
    ; attachment_sweep = None
    }
;;

(* [observe] and [reclaim] are defined below [sweep_attachments] so [reclaim]
   also runs the fail-closed attachment sweep when no unclassified entries exist. *)

(* {1 Attachment reachability} *)

type attachment_reachability =
  { live_sha256s : String_set.t
  ; total_blobs : int
  ; unreferenced_sha256s : String_set.t
  ; scanned_files : int
  }

let is_skippable_scan_name = Tool_blob_maintenance.is_skippable_scan_name

(* A scanned text keeps an attachment blob alive when it names the blob as a
   canonical [att_<64hex>] anywhere, or by the bare [/api/v1/media/<64hex>] or
   [![[media:<64hex>]]] form. The wiki lint accepts the bare forms and the
   media route serves them from this store first. *)
let referenced_attachment_sha256s text =
  List.fold_left
    (fun live sha256 -> String_set.add sha256 live)
    (Attachment_store.referenced_sha256_of_json_text text)
    (Media_ref_scan.extract_bare_media_digests text)
;;

let names_stored_bytes ~base_path ~path json =
  Tool_blob_maintenance.names_a_blob ~base_path ~path json
  || not (String_set.is_empty (referenced_attachment_sha256s (Yojson.Safe.to_string json)))
;;

let scan_file_for_attachments ~base_path path (live, scanned) =
  match Fs_compat.load_owned_regular_file ~ownership_root:base_path path with
  | Ok (Some payload) ->
    let found = referenced_attachment_sha256s payload in
    Ok (String_set.union live found, scanned + 1)
  | Ok None -> Ok (live, scanned)
  | Error err ->
    Error
      (Printf.sprintf
         "attachment reachability read failed on %s: %s"
         path
         (Fs_compat.owned_regular_file_read_error_to_string err))
;;

let rec walk_for_attachments ~base_path path acc =
  let open Result.Syntax in
  match Unix.lstat path with
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> Ok acc
  | exception Unix.Unix_error (code, fn, arg) ->
    Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code))
  | { Unix.st_kind = Unix.S_REG; _ } -> scan_file_for_attachments ~base_path path acc
  | { Unix.st_kind = Unix.S_DIR; _ } ->
    let* entries =
      try Ok (Sys.readdir path |> Array.to_list) with
      | Sys_error msg -> Error (Printf.sprintf "readdir(%s): %s" path msg)
      | Unix.Unix_error (code, fn, arg) ->
        Error (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message code))
    in
    List.fold_left
      (fun acc_res name ->
         let* acc = acc_res in
         if is_skippable_scan_name name
         then Ok acc
         else walk_for_attachments ~base_path (Filename.concat path name) acc)
      (Ok acc)
      entries
  | { Unix.st_kind =
        Unix.S_CHR | Unix.S_BLK | Unix.S_LNK | Unix.S_FIFO | Unix.S_SOCK
    ; _
    } ->
    Ok acc
;;

let scan_blob_bodies_for_attachments ~base_path ~roots (live, scanned) =
  let open Result.Syntax in
  let blob_store = Tool_blob_store.create ~base_path in
  let* referenced_blob_sha256s =
    List.fold_left
      (fun acc_res root ->
         let* acc = acc_res in
         let* sha256s =
           Tool_blob_maintenance.live_sha256s_in_tree ~base_path ~root
           |> Result.map_error Tool_blob_maintenance.error_to_string
         in
         Ok (List.fold_left (fun s h -> Digest_set.add h s) acc sha256s))
      (Ok Digest_set.empty)
      roots
  in
  Digest_set.fold
    (fun sha256 acc_res ->
       let* live, scanned = acc_res in
       match
         Tool_blob_store.fetch_bounded
           blob_store
           ~sha256
           ~max_bytes:Tool_blob_store.max_served_bytes
       with
       | Ok (Some body) ->
         let found = referenced_attachment_sha256s body in
         Ok (String_set.union live found, scanned + 1)
       | Ok None ->
         Error
           (Printf.sprintf
              "attachment reachability missing tool blob body %s referenced by durable records"
              (Agent_core_sha256.to_hex sha256))
       | Error err ->
         Error
           (Printf.sprintf
              "attachment reachability failed reading tool blob body %s: %s"
              (Agent_core_sha256.to_hex sha256)
              (Tool_blob_store.fetch_error_to_string err)))
    referenced_blob_sha256s
    (Ok (live, scanned))
;;

let scan_attachment_reachability ~base_path ~scope =
  let open Result.Syntax in
  let store = Attachment_store.create ~base_path in
  let* blobs = Attachment_store.list_all_blobs store in
  let consumer_roots = Tool_blob_maintenance.attachment_consumer_paths scope ~base_path in
  let config_keepers_dir = scope.Tool_blob_maintenance.config_keepers_dir ~base_path in
  let all_roots = config_keepers_dir :: consumer_roots in
  let* live_from_files, scanned_files =
    List.fold_left
      (fun acc_res root ->
         let* acc = acc_res in
         walk_for_attachments ~base_path root acc)
      (Ok (String_set.empty, 0))
      all_roots
  in
  let blob_body_roots = Tool_blob_maintenance.blob_body_consumer_paths scope ~base_path in
  let* live_from_files, scanned_files =
    scan_blob_bodies_for_attachments
      ~base_path
      ~roots:blob_body_roots
      (live_from_files, scanned_files)
  in
  let* ephemeral_pins = Attachment_store.list_all_ephemeral_pins store in
  let live_sha256s = String_set.union live_from_files ephemeral_pins in
  let unreferenced_sha256s =
    List.fold_left
      (fun acc sha ->
         if String_set.mem sha live_sha256s then acc else String_set.add sha acc)
      String_set.empty
      blobs
  in
  Ok
    { live_sha256s
    ; total_blobs = List.length blobs
    ; unreferenced_sha256s
    ; scanned_files
    }
;;

let sweep_attachments
      ?(min_age_seconds = Masc_time_constants.day)
      ?(now = Unix.gettimeofday ())
      ~base_path
      ~scope
      ()
  =
  let open Result.Syntax in
  let store = Attachment_store.create ~base_path in
  let* blobs = Attachment_store.list_all_blobs store in
  if blobs = []
  then
    Ok
      { total_blobs = 0
      ; live_blobs = 0
      ; unreferenced_blobs = 0
      ; deleted = 0
      ; retained_within_grace = 0
      ; delete_failures = 0
      ; blocked_by_unclassified = false
      }
  else (
    let* unclassified =
      Tool_blob_maintenance.unclassified_entries ~base_path scope
      |> Result.map_error Tool_blob_maintenance.error_to_string
    in
    let* reach = scan_attachment_reachability ~base_path ~scope in
    let unreferenced_count = String_set.cardinal reach.unreferenced_sha256s in
    let live_count = reach.total_blobs - unreferenced_count in
    if unclassified <> []
    then
      Ok
        { total_blobs = reach.total_blobs
        ; live_blobs = live_count
        ; unreferenced_blobs = unreferenced_count
        ; deleted = 0
        ; retained_within_grace = 0
        ; delete_failures = 0
        ; blocked_by_unclassified = true
        }
    else (
      let min_age = Float.max 0.0 min_age_seconds in
      let age_cutoff = now -. min_age in
      let* fresh_ephemeral_pins = Attachment_store.list_all_ephemeral_pins store in
      let deleted, retained_within_grace, delete_failures =
        String_set.fold
          (fun sha256 (del, ret, fail) ->
             if String_set.mem sha256 fresh_ephemeral_pins
             then del, ret + 1, fail
             else (
               match Attachment_store.blob_last_modified_at store ~sha256 with
               | Ok None -> del, ret, fail
               | Ok (Some modified_at) ->
                 if min_age <= 0.0 || modified_at <= age_cutoff
                 then (
                   match Attachment_store.delete_unreferenced store ~sha256 with
                   | Ok true -> del + 1, ret, fail
                   | Ok false -> del, ret, fail
                   | Error _ -> del, ret, fail + 1)
                 else del, ret + 1, fail
               | Error _ -> del, ret, fail + 1))
          reach.unreferenced_sha256s
          (0, 0, 0)
      in
      Ok
        { total_blobs = reach.total_blobs
        ; live_blobs = live_count
        ; unreferenced_blobs = unreferenced_count
        ; deleted
        ; retained_within_grace
        ; delete_failures
        ; blocked_by_unclassified = false
        }))
;;

let observe ~base_path ~scope =
  scan_internal ~reclaim_mode:false ~min_age_seconds:0.0 ~base_path ~scope
;;

let reclaim ?(min_age_seconds = Masc_time_constants.day) ~base_path ~scope () =
  let min_age = Float.max 0.0 min_age_seconds in
  match scan_internal ~reclaim_mode:true ~min_age_seconds:min_age ~base_path ~scope with
  | Error _ as err -> err
  | Ok report ->
    if report.unclassified <> []
    then Ok report
    else (
      let att_res =
        sweep_attachments
          ~min_age_seconds:min_age
          ~now:report.scan_started_at
          ~base_path
          ~scope
          ()
      in
      (match att_res with
       | Error detail ->
         Printf.eprintf
           "tool blob sweep: attachment sweep failed fail-closed (0 attachments deleted): %s\n%!"
           detail
       | Ok att when att.blocked_by_unclassified ->
         Printf.eprintf
           "tool blob sweep: attachment sweep blocked by unclassified entries (0 attachments deleted)\n%!"
       | Ok att when att.delete_failures > 0 ->
         Printf.eprintf
           "tool blob sweep: attachment sweep reported %d delete failure(s) (deleted=%d)\n%!"
           att.delete_failures
           att.deleted
       | Ok _ -> ());
      Ok { report with attachment_sweep = Some att_res })
;;
