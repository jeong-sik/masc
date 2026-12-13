module Log = Librarian_log
module Codec = Librarian_log_codec
module Digest = Agent_core.Checkpoint_objects

let suffix = ".memory-log.jsonl"
let archive_suffix = ".memory-archive.jsonl"

let path_for_keepers_dir ~keepers_dir ~keeper_id =
  Filename.concat keepers_dir (keeper_id ^ suffix)
;;

let archive_path_for_keepers_dir ~keepers_dir ~keeper_id =
  Filename.concat keepers_dir (keeper_id ^ archive_suffix)
;;

let archive_path_of_log_path log_path =
  let slen = String.length suffix in
  let plen = String.length log_path in
  if plen >= slen && String.equal (String.sub log_path (plen - slen) slen) suffix
  then String.sub log_path 0 (plen - slen) ^ archive_suffix
  else log_path ^ ".archive.jsonl"
;;

type tail =
  | Nothing_written
  | Written of
      { rows_end : int
      ; last_at : int
      ; row_sha : Agent_core.Checkpoint_objects.digest
      ; last : Log.line
      }

module Row = Librarian_recovery_laws.Row
module Journal = Librarian_delivery_laws

type inconsistency = Row.fault

let inconsistency_to_string : inconsistency -> string = function
  | Bad_sequence -> "commit sequence must be positive"
  | Bad_position -> "commit position disagrees with the covered unit or skip"
  | Bad_effects -> "commit cause does not permit these effects"
  | Bad_snapshot -> "snapshot digests disagree with the commit cause"
;;

type undecodable =
  | Not_json
  | Malformed of Keeper_memory_os_types.wire_error
  | Inconsistent of inconsistency

type read_error =
  | Read_failed of
      { path : string
      ; detail : string
      }
  | Tail_undecodable of
      { offset : int
      ; rows_end : int
      ; row_sha : Agent_core.Checkpoint_objects.digest
      ; reason : undecodable
      }
  | Moved_while_reading

let same (left : Digest.digest) (right : Digest.digest) =
  String.equal (left :> string) (right :> string)
;;

let hole_reason : Log.hole -> (Keeper_turn_log.Log_id.t, Keeper_turn_log.mark) Journal.cause = function
  | Content_missing _ | Operator_skipped _ | Item_exceeds_window _ -> Content
  | Unknown_span { after; _ } -> Unknown_span after
  | Line_unreadable { offset; _ } -> Refused_line offset
  | Turn_log_replaced { from; to_ } -> Replaced (from, to_)
  | Position_lost { offset; _ } -> Cut offset
;;

let skip (c : Log.commit) hole =
  let eq = Keeper_turn_log.Log_id.equal in
  match hole_reason hole with
  | Replaced (from, target) ->
    Row.Skip (true, eq c.turn_log target && not (eq from target))
  | Cut _ -> Row.Skip (true, true)
  | (Content | Unknown_span _ | Refused_line _) as reason ->
    let permitted =
      match c.covers_through with
      | Before_first -> false
      | Through { line; within } ->
        let ending : Journal.boundary =
          match within with Whole -> Complete | Item _ | Bound_item _ -> Partial true
        in
        Journal.allows_pass ( = ) reason line c.covered ending
    in
    Row.Skip (false, permitted)
;;

let inconsistency : Log.line -> inconsistency option = function
  | Started s ->
    if Row.position Origin s.turn_log_offset then None else Some Bad_position
  | Committed c ->
    let point : Row.point =
      match c.covers_through with
      | Before_first -> Origin
      | Through { line; within = Whole } -> Complete line
      | Through { line; within = Item _ | Bound_item _ } -> Inside line
    in
    let cause : Row.cause =
      match c.cause with
      | Direct _ -> Direct
      | Read _ -> Answer true
      | Make_room _ | Molt_and_synthesize _ -> Answer false
      | Checkpoint _ -> Checkpoint
      | Adopt { observed; _ } -> Adoption (same observed c.after)
      | Skip { hole } -> skip c hole
    in
    let effects : Row.effects =
      { facts = Librarian_envelope.changes_facts c.effects
      ; notes = not (List.is_empty c.effects.not_applied && List.is_empty c.effects.sources)
      ; promotions = not (List.is_empty c.effects.promotions)
      }
    in
    Row.check c.seq cause effects (same c.basis c.after) point c.turn_log_offset
;;

let checked json =
  match Codec.of_json json with
  | Error error -> Error (Malformed error)
  | Ok line ->
    match inconsistency line with
    | Some fault -> Error (Inconsistent fault)
    | None -> Ok line
;;

let decode row =
  match Yojson.Safe.from_string row with
  | exception Yojson.Json_error _ -> Error Not_json
  | json -> checked json
;;

let window path ~from ~previous_row_wanted =
  match
    Fs_compat.read_private_jsonl_window_locked_result path ~from ~max_rows:1 ~previous_row_wanted
  with
  | Fs_compat.Private_file_succeeded window
  | Fs_compat.Private_file_succeeded_with_cleanup_failure { value = window; _ } -> Ok window
  | Fs_compat.Private_file_failed error
  | Fs_compat.Private_file_failed_with_cleanup_failure { error; _ } ->
    Error (Read_failed { path; detail = Fs_compat.Private_jsonl_rows.error_to_string error })
;;

let tail_row ~offset ~rows_end row =
  let row_sha = Digest.digest_of_bytes row in
  match decode row with
  | Ok last -> Ok (Written { rows_end; last_at = offset; row_sha; last })
  | Error reason -> Error (Tail_undecodable { offset; rows_end; row_sha; reason })
;;

let confirmed_tail ?predecessor path =
  let check (offset, prior) ~at row =
    if Librarian_recovery_laws.Receipt.check same offset prior at
         (Option.map Digest.digest_of_bytes row)
    then Ok ()
    else Error "The preceding Memory journal row changed before confirmation"
  in
  match Fs_compat.confirm_private_jsonl_tail_locked_result
          ?validate_previous_row:(Option.map check predecessor) path with
  | Fs_compat.Private_file_succeeded last
  | Fs_compat.Private_file_succeeded_with_cleanup_failure { value = last; _ } ->
    (match last with
     | None -> Ok Nothing_written
     | Some (offset, row) -> tail_row ~offset ~rows_end:(offset + String.length row + 1) row)
  | Fs_compat.Private_file_failed error
  | Fs_compat.Private_file_failed_with_cleanup_failure { error; _ } ->
    Error (Read_failed { path; detail = Fs_compat.Private_jsonl_rows.error_to_string error })
;;

(* Two locked reads: where the lines end, then the line before that end. *)
let read_tail path =
  let ( let* ) = Result.bind in
  let* first = window path ~from:0 ~previous_row_wanted:No_previous_row in
  match first with
  | Fs_compat.Private_jsonl_window.Window_missing -> Ok Nothing_written
  | Window_present { rows_end = 0; _ } -> Ok Nothing_written
  | Window_present { rows_end; _ } ->
    let* second = window path ~from:rows_end ~previous_row_wanted:(Nearest_accepted (fun (_ : string) -> true)) in
    (match second with
     | Window_missing -> Error Moved_while_reading
     | Window_present { rows_end = now; _ } when rows_end <> now -> Error Moved_while_reading
     | Window_present { from_starts_row = false; _ }
     | Window_present { from_starts_row = true; previous_row = None; _ } ->
       Error Moved_while_reading
     | Window_present { from_starts_row = true; previous_row = Some (offset, row); _ } ->
       (* The reader says where the line before the end starts. It has to end
          where the first read said the lines end. *)
       if not (Int.equal (offset + String.length row + 1) rows_end)
       then Error Moved_while_reading
       else tail_row ~offset ~rows_end row)
;;

type scanned =
  { at : int
  ; line : (Log.line, undecodable) result
  }

(* A line is 8 to 10 KB (RFC §10), so one locked read holds well under a
   megabyte. *)
let scan_window_rows = 64

let fold_with_raw path ~init ~f =
  Private_jsonl_scan.fold_decoded path ~rows_per_read:scan_window_rows
    ~decode:(fun ~at row -> { at; line = decode row }, row)
    ~init
    ~f:(fun acc (scanned, row) -> f acc scanned row)
;;

let fold path ~init ~f =
  fold_with_raw path ~init ~f:(fun acc scanned _raw -> f acc scanned)
;;

type append_error =
  | Invalid_line of string
  | End_moved of
      { expected : int
      ; actual : int
      }
  | Directory_unavailable of
      { path : string
      ; detail : string
      }
  | Write_failed of
      { path : string
      ; detail : string
      }

type appended =
  { new_end : int
  ; row_sha : Agent_core.Checkpoint_objects.digest
  ; at : int
  }

let validate_previous expected row =
  if Librarian_recovery_laws.Tail.accepts same expected (Option.map Digest.digest_of_bytes row)
  then Ok ()
  else Error "Memory journal predecessor changed at the same offset"
;;

(* Both raw publication calls, including skips and adoptions, pass here.
   Keep clock admission separate from the decoder used by recovery. *)
let prepare ?(prior = []) (line : Log.line) =
  let times =
    match line with
    | Started { at; _ } -> Librarian_commit_time.clock at
    | Committed { at; cause; effects; _ } ->
      Librarian_commit_time.check ~prior ~at ~cause ~effects
  in
  let open Result.Syntax in
  let* () = Result.map_error (fun detail -> Invalid_line detail) times in
  try
    let bytes = Yojson.Safe.to_string (Codec.to_json line) in
    match decode bytes with
    | Error Not_json -> Error (Invalid_line "commit cannot be encoded as JSON")
    | Error (Malformed e) -> Error (Invalid_line (Keeper_memory_os_types.wire_error_to_string e))
    | Error (Inconsistent fault) -> Error (Invalid_line (inconsistency_to_string fault))
    | Ok _ -> Ok (bytes ^ "\n", Digest.digest_of_bytes bytes)
  with
  | Invalid_argument detail | Yojson.Json_error detail -> Error (Invalid_line detail)
;;

let append ?previous ?prior_facts ~path ~at_end line =
  let open Result.Syntax in
  let prior = if Option.is_some previous then prior_facts else None in
  let* row, row_sha = prepare ?prior line in
  let dir = Filename.dirname path in
  (* The offset-checked append does not create its directory. *)
  match Fs_compat.mkdir_p dir with
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn -> Error (Directory_unavailable { path = dir; detail = Printexc.to_string exn })
  | () ->
    (match
       Fs_compat.append_private_jsonl_durable_locked_at_end_offset_result
         ?validate_last_row:(Option.map validate_previous previous) path
         ~expected_end_offset:at_end row
     with
     | exception ((Unix.Unix_error _ | Sys_error _ | End_of_file) as exn) ->
       Error (Write_failed { path; detail = Printexc.to_string exn })
     (* The line is on disk. A cleanup failure is about the descriptor, and
        calling it a write failure would invite a second append. *)
     | Fs_compat.Private_file_succeeded new_end
     | Fs_compat.Private_file_succeeded_with_cleanup_failure { value = new_end; _ } ->
       Ok { new_end; row_sha; at = new_end - String.length row }
     | Fs_compat.Private_file_failed (Fs_compat.End_offset_mismatch { expected; actual })
     | Fs_compat.Private_file_failed_with_cleanup_failure
         { error = Fs_compat.End_offset_mismatch { expected; actual }; _ } ->
       Error (End_moved { expected; actual })
     (* The helper says this when the offset it was given is the file's
        length and the file ends in a fragment. The tail that was read ended
        at a line break, so the file is not the one that was read. *)
     | Fs_compat.Private_file_failed Fs_compat.Incomplete_jsonl_tail
     | Fs_compat.Private_file_failed_with_cleanup_failure
         { error = Fs_compat.Incomplete_jsonl_tail; _ } ->
       Error (End_moved { expected = at_end; actual = at_end })
     | Fs_compat.Private_file_failed
         (( Fs_compat.Incomplete_jsonl_tail_truncate_failed _
          | Fs_compat.Existing_jsonl_refused _
          | Fs_compat.Invalid_jsonl_suffix
          | Fs_compat.Negative_expected_end_offset _
          | Fs_compat.Durable_jsonl_append_failed _ ) as error)
     | Fs_compat.Private_file_failed_with_cleanup_failure
         { error =
             ( Fs_compat.Incomplete_jsonl_tail_truncate_failed _
             | Fs_compat.Existing_jsonl_refused _
             | Fs_compat.Invalid_jsonl_suffix
             | Fs_compat.Negative_expected_end_offset _
             | Fs_compat.Durable_jsonl_append_failed _ ) as error
         ; _
         } ->
       Error (Write_failed { path; detail = Fs_compat.private_jsonl_append_error_to_string error }))
;;

let last_row bytes =
  let last = String.length bytes - 1 in
  if last < 0 || bytes.[last] <> '\n' then None
  else
    let first =
      match String.rindex_from_opt bytes (last - 1) '\n' with
      | None -> 0
      | Some prior -> prior + 1
    in
    Some (String.sub bytes first (last - first))
;;

let rewrite_compacted ?previous ~path ~at_end line =
  let open Result.Syntax in
  let* row, row_sha = prepare line in
  let dir = Filename.dirname path in
  match Fs_compat.mkdir_p dir with
  | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
  | exception exn -> Error (Directory_unavailable { path = dir; detail = Printexc.to_string exn })
  | () ->
    (match Fs_compat.rewrite_private_file_durable_locked_result ~strict:true path (fun original ->
       let actual = String.length original in
       if actual <> at_end then None, Error (End_moved { expected = at_end; actual })
       else
         let valid = Option.fold ~none:(Ok ())
             ~some:(fun expected -> validate_previous expected (last_row original)) previous in
         match valid with
         | Error detail -> None, Error (Write_failed { path; detail })
         | Ok () -> Some row, Ok { new_end = String.length row; row_sha; at = 0 }) with
     | exception ((Unix.Unix_error _ | Sys_error _ | End_of_file) as exn) ->
       Error (Write_failed { path; detail = Printexc.to_string exn })
     | Ok outcome -> outcome
     | Error detail -> Error (Write_failed { path; detail }))
;;

let confirm_checkpoint ~path line =
  let ( let* ) = Option.bind in
  let* row, expected = Result.to_option (prepare line) in
  match confirmed_tail path with
  | Ok (Written { rows_end; last_at; row_sha; _ })
    when Librarian_recovery_laws.Receipt.baseline same
           (String.length row, expected) last_at (rows_end, row_sha) ->
    Some { new_end = rows_end; at = last_at; row_sha }
  | Ok (Nothing_written | Written _) | Error _ -> None
;;
