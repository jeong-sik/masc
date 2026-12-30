type batch_id = string
type seq = int

type batch_header = {
  batch_id : batch_id;
  author : string;
  started_at : string;
  expected_changes : int;
}

type change_entry = {
  seq : seq;
  batch_id : batch_id;
  fact_id : string;
  summary : string;
  payload : Yojson.Safe.t;
  recorded_at : string;
}

type log_record =
  | Prepared of batch_header
  | Change of change_entry
  | Committed of { batch_id : batch_id; committed_at : string; final_seq : seq }
  | Aborted of { batch_id : batch_id; aborted_at : string; reason : string }

type error =
  | Unknown_record_kind of string
  | Missing_field of string
  | Invalid_field of { field : string; detail : string }
  | Malformed_json of string
  | Io_error of string
  | Invalid_batch of string

type recovery_report = {
  committed_changes : change_entry list;
  incomplete_batches : batch_header list;
  aborted_batches : batch_id list;
  last_committed_seq : seq;
}

type prepared = {
  header : batch_header;
  after_seq : seq;
  log_end : int;
}

open Result.Syntax

let error_to_string = function
  | Unknown_record_kind kind ->
    Printf.sprintf "unknown_record_kind(%s)" kind
  | Missing_field field ->
    Printf.sprintf "missing_field(%s)" field
  | Invalid_field { field; detail } ->
    Printf.sprintf "invalid_field(%s: %s)" field detail
  | Malformed_json detail ->
    Printf.sprintf "malformed_json(%s)" detail
  | Io_error detail ->
    Printf.sprintf "io_error(%s)" detail
  | Invalid_batch detail ->
    Printf.sprintf "invalid_batch(%s)" detail

type record_kind =
  | Kind_prepared
  | Kind_change
  | Kind_committed
  | Kind_aborted

let kind_wire_pairs =
  [ "prepared", Kind_prepared
  ; "change", Kind_change
  ; "committed", Kind_committed
  ; "aborted", Kind_aborted
  ]

let kind_to_wire = function
  | Kind_prepared -> "prepared"
  | Kind_change -> "change"
  | Kind_committed -> "committed"
  | Kind_aborted -> "aborted"

let kind_of_wire raw =
  match List.assoc_opt raw kind_wire_pairs with
  | Some kind -> Ok kind
  | None -> Error (Unknown_record_kind raw)

let record_to_yojson = function
  | Prepared { batch_id; author; started_at; expected_changes } ->
    `Assoc
      [ "kind", `String (kind_to_wire Kind_prepared)
      ; "batch_id", `String batch_id
      ; "author", `String author
      ; "started_at", `String started_at
      ; "expected_changes", `Int expected_changes
      ]
  | Change { seq; batch_id; fact_id; summary; payload; recorded_at } ->
    `Assoc
      [ "kind", `String (kind_to_wire Kind_change)
      ; "seq", `Int seq
      ; "batch_id", `String batch_id
      ; "fact_id", `String fact_id
      ; "summary", `String summary
      ; "payload", payload
      ; "recorded_at", `String recorded_at
      ]
  | Committed { batch_id; committed_at; final_seq } ->
    `Assoc
      [ "kind", `String (kind_to_wire Kind_committed)
      ; "batch_id", `String batch_id
      ; "committed_at", `String committed_at
      ; "final_seq", `Int final_seq
      ]
  | Aborted { batch_id; aborted_at; reason } ->
    `Assoc
      [ "kind", `String (kind_to_wire Kind_aborted)
      ; "batch_id", `String batch_id
      ; "aborted_at", `String aborted_at
      ; "reason", `String reason
      ]

let require_object = function
  | `Assoc fields -> Ok fields
  | _ ->
    Error
      (Invalid_field
         { field = "record"; detail = "log record must be a JSON object" })

let require_field field fields =
  match List.assoc_opt field fields with
  | Some value -> Ok value
  | None -> Error (Missing_field field)

let has_newline text =
  String.exists (fun ch -> Char.equal ch '\n' || Char.equal ch '\r') text

let require_nonblank_string ~allow_newline field fields =
  let* value = require_field field fields in
  match value with
  | `String s ->
    if String.equal (String.trim s) "" then
      Error (Invalid_field { field; detail = "must be a non-blank string" })
    else if (not allow_newline) && has_newline s then
      Error
        (Invalid_field { field; detail = "must be a single line without newlines" })
    else
      Ok s
  | _ ->
    Error (Invalid_field { field; detail = "expected string" })

let require_int ~min_value field fields =
  let* value = require_field field fields in
  match value with
  | `Int n ->
    if n < min_value then
      Error
        (Invalid_field
           { field
           ; detail = Printf.sprintf "must be >= %d (got %d)" min_value n
           })
    else
      Ok n
  | _ ->
    Error (Invalid_field { field; detail = "expected integer" })

let decode_prepared fields =
  let* batch_id =
    require_nonblank_string ~allow_newline:false "batch_id" fields
  in
  let* author =
    require_nonblank_string ~allow_newline:false "author" fields
  in
  let* started_at =
    require_nonblank_string ~allow_newline:false "started_at" fields
  in
  let* expected_changes =
    require_int ~min_value:0 "expected_changes" fields
  in
  Ok (Prepared { batch_id; author; started_at; expected_changes })

(* [summary] and [reason] are free text: a claim, a conflict description and
   an exclusion reason come from a model answer, and an abort reason is an
   error message. They may hold line breaks; the JSON string escapes them, so
   the record stays one JSONL line. Identifiers and timestamps stay single
   lines. *)
let decode_change fields =
  let* seq = require_int ~min_value:1 "seq" fields in
  let* batch_id =
    require_nonblank_string ~allow_newline:false "batch_id" fields
  in
  let* fact_id =
    require_nonblank_string ~allow_newline:false "fact_id" fields
  in
  let* summary =
    require_nonblank_string ~allow_newline:true "summary" fields
  in
  let* payload = require_field "payload" fields in
  let* recorded_at =
    require_nonblank_string ~allow_newline:false "recorded_at" fields
  in
  Ok (Change { seq; batch_id; fact_id; summary; payload; recorded_at })

let decode_committed fields =
  let* batch_id =
    require_nonblank_string ~allow_newline:false "batch_id" fields
  in
  let* committed_at =
    require_nonblank_string ~allow_newline:false "committed_at" fields
  in
  let* final_seq = require_int ~min_value:0 "final_seq" fields in
  Ok (Committed { batch_id; committed_at; final_seq })

let decode_aborted fields =
  let* batch_id =
    require_nonblank_string ~allow_newline:false "batch_id" fields
  in
  let* aborted_at =
    require_nonblank_string ~allow_newline:false "aborted_at" fields
  in
  let* reason =
    require_nonblank_string ~allow_newline:true "reason" fields
  in
  Ok (Aborted { batch_id; aborted_at; reason })

let record_of_yojson json =
  let* fields = require_object json in
  let* raw_kind =
    require_nonblank_string ~allow_newline:false "kind" fields
  in
  let* kind = kind_of_wire raw_kind in
  match kind with
  | Kind_prepared -> decode_prepared fields
  | Kind_change -> decode_change fields
  | Kind_committed -> decode_committed fields
  | Kind_aborted -> decode_aborted fields

let record_of_json_line line =
  let* json =
    try Ok (Yojson.Safe.from_string line) with
    | Yojson.Json_error detail -> Error (Malformed_json detail)
  in
  record_of_yojson json

(* The line is written only when [record_of_json_line] reads it back: a line
   the reader refuses would stop every later [recover_file] of the log. The
   check reads the encoded string, so a payload that encodes to text the JSON
   parser refuses is caught too. *)
let record_to_json_line record =
  let line = Yojson.Safe.to_string (record_to_yojson record) in
  let* (_ : log_record) = record_of_json_line line in
  Ok line

let payload_of_records records =
  let* rev_lines =
    List.fold_left
      (fun acc record ->
         let* lines = acc in
         let* line = record_to_json_line record in
         Ok (line :: lines))
      (Ok [])
      records
  in
  Ok (String.concat "\n" (List.rev rev_lines) ^ "\n")

module String_map = Map.Make (String)

type batch_lifecycle =
  | In_flight of { header : batch_header; rev_changes : change_entry list }
  | Batch_committed of
      { header : batch_header
      ; changes : change_entry list
      ; final_seq : seq
      }
  | Batch_aborted of { batch_id : batch_id }

let changes_are_monotonic ~after_seq (changes : change_entry list) =
  let rec loop prev = function
    | [] -> true
    | (entry : change_entry) :: rest ->
      if entry.seq <= prev then false else loop entry.seq rest
  in
  loop after_seq changes

let batch_matches_commit
    ~last_committed_seq
    ~(header : batch_header)
    ~(changes : change_entry list)
    ~final_seq =
  let count = List.length changes in
  if count <> header.expected_changes then
    false
  else if not (changes_are_monotonic ~after_seq:last_committed_seq changes) then
    false
  else
    match List.rev changes with
    | [] -> final_seq = last_committed_seq
    | last :: _ -> last.seq = final_seq

(* The map says whether an id is new to [order_rev] or [aborted_rev], so neither
   list is searched for it. *)
let recover (records : log_record list) : recovery_report =
  let batches, prepared_order_rev, committed_groups_rev, aborted_rev, last_seq =
    List.fold_left
      (fun (batches, order_rev, committed_rev, aborted_rev, last_seq) record ->
         match record with
         | Prepared header ->
           (match String_map.find_opt header.batch_id batches with
            | Some (Batch_committed _ | Batch_aborted _) ->
              batches, order_rev, committed_rev, aborted_rev, last_seq
            | (Some (In_flight _) | None) as known ->
              let batches =
                String_map.add
                  header.batch_id
                  (In_flight { header; rev_changes = [] })
                  batches
              in
              let order_rev =
                if Option.is_none known then header.batch_id :: order_rev else order_rev
              in
              batches, order_rev, committed_rev, aborted_rev, last_seq)
         | Change entry ->
           (match String_map.find_opt entry.batch_id batches with
            | Some (In_flight { header; rev_changes }) ->
              let batches =
                String_map.add
                  entry.batch_id
                  (In_flight { header; rev_changes = entry :: rev_changes })
                  batches
              in
              batches, order_rev, committed_rev, aborted_rev, last_seq
            | Some (Batch_committed _ | Batch_aborted _) | None ->
              batches, order_rev, committed_rev, aborted_rev, last_seq)
         | Committed { batch_id; committed_at = _; final_seq } ->
           (match String_map.find_opt batch_id batches with
            | Some (In_flight { header; rev_changes }) ->
              let changes = List.rev rev_changes in
              if
                batch_matches_commit
                  ~last_committed_seq:last_seq
                  ~header
                  ~changes
                  ~final_seq
              then
                let batches =
                  String_map.add
                    batch_id
                    (Batch_committed { header; changes; final_seq })
                    batches
                in
                let next_last_seq = Int.max last_seq final_seq in
                ( batches
                , order_rev
                , changes :: committed_rev
                , aborted_rev
                , next_last_seq )
              else
                batches, order_rev, committed_rev, aborted_rev, last_seq
            | Some (Batch_committed _ | Batch_aborted _) | None ->
              batches, order_rev, committed_rev, aborted_rev, last_seq)
         | Aborted { batch_id; aborted_at = _; reason = _ } ->
           (match String_map.find_opt batch_id batches with
            | Some (Batch_committed _ | Batch_aborted _) ->
              batches, order_rev, committed_rev, aborted_rev, last_seq
            | Some (In_flight _) | None ->
              let batches =
                String_map.add batch_id (Batch_aborted { batch_id }) batches
              in
              batches, order_rev, committed_rev, batch_id :: aborted_rev, last_seq))
      (String_map.empty, [], [], [], 0)
      records
  in
  let prepared_order = List.rev prepared_order_rev in
  let incomplete_batches =
    List.filter_map
      (fun batch_id ->
         match String_map.find_opt batch_id batches with
         | Some (In_flight { header; _ }) -> Some header
         | Some (Batch_committed _ | Batch_aborted _) | None -> None)
      prepared_order
  in
  let committed_changes = List.concat (List.rev committed_groups_rev) in
  { committed_changes
  ; incomplete_batches
  ; aborted_batches = List.rev aborted_rev
  ; last_committed_seq = last_seq
  }

module String_set = Set_util.StringSet

(* Whom a change is about: the claim or the conflict it moved, and the Keepers
   whose facts it names. *)
type subject =
  { entry : string option
  ; keepers : string list
  }

let vanished_field = "vanished_keepers"
let reduced_field = "reduced_keepers"

let shrink_payload (change : Workspace_memory_ledger.provenance_change) =
  let stage value = `String (Workspace_memory_ledger.corroboration_stage_to_string value) in
  let names ids = `List (List.map (fun id -> `String id) ids) in
  `Assoc
    [ "kind", `String "claim_shrank"
    ; "claim_id", `String change.provenance.claim_id
    ; "prior_support_count", `Int change.prior_support_count
    ; "support_count", `Int change.provenance.support_count
    ; "prior_stage", stage change.prior_stage
    ; "stage", stage change.provenance.stage
    ; vanished_field, names change.vanished_keepers
    ; reduced_field, names change.reduced_keepers
    ]
;;

(* Losing part of a Keeper's support requires the same read authority
   as losing all of it. Read only the names on this change, including
   on pages with no earlier group creation to establish ownership. *)
let shrink_keepers fields =
  let read ~required field =
    let invalid detail = Error (Invalid_field { field; detail }) in
    match List.filter (fun (key, _) -> String.equal key field) fields with
    | [] -> if required then Error (Missing_field field) else Ok []
    | [ _, `List names ] ->
      Masc_result_list.map (function
        | `String name when String.trim name <> "" && not (has_newline name) -> Ok name
        | _ -> invalid "expected Keeper names") names
    | _ -> invalid "expected one array"
  in
  let* vanished = read ~required:true vanished_field in
  let* reduced = read ~required:false reduced_field in
  let keepers = vanished @ reduced in
  if String_set.cardinal (String_set.of_list keepers) = List.length keepers then Ok keepers
  else Error (Invalid_field { field = reduced_field; detail = "a Keeper appears twice" })
;;

(* The payloads are those the curator writes
   ([Server_workspace_memory_curator]). Of a payload this cannot decode nobody
   can say whose words it holds, so it is an error. *)
let subject_of_change (change : change_entry) =
  let* fields = require_object change.payload in
  let word field = require_nonblank_string ~allow_newline:false field fields in
  let of_fact ~entry =
    let* json = require_field "fact" fields in
    let* fact =
      Workspace_memory_ledger.fact_ref_of_json json
      |> Result.map_error (fun detail -> Invalid_field { field = "fact"; detail })
    in
    Ok { entry; keepers = [ Workspace_memory_ledger.fact_keeper_id fact ] }
  in
  let entry = Some change.fact_id in
  let* kind = word "kind" in
  match kind with
  | "claim_created" | "claim_joined" | "conflict_created" | "conflict_joined" -> of_fact ~entry
  | "fact_excluded" -> of_fact ~entry:None
  | "claim_support_moved" ->
    let* keeper = word "keeper_id" in
    Ok { entry; keepers = [ keeper ] }
  | "claim_shrank" ->
    let* keepers = shrink_keepers fields in
    Ok { entry; keepers }
  | "claim_retracted" | "conflict_dissolved" -> Ok { entry; keepers = [] }
  | kind -> Error (Unknown_record_kind kind)

let for_reader ~reads_keeper (report : recovery_report) =
  let* changes =
    Masc_result_list.map
      (fun change ->
         let* subject = subject_of_change change in
         Ok (change, subject))
      report.committed_changes
  in
  let readable subject = List.for_all reads_keeper subject.keepers in
  (* One batch can create a claim from the facts of two Keepers. Each change
     then holds the whole sentence and names only its own fact. *)
  let withheld_entries =
    List.fold_left
      (fun withheld (_, subject) ->
         match subject.entry with
         | Some entry when not (readable subject) -> String_set.add entry withheld
         | Some _ | None -> withheld)
      String_set.empty
      changes
  in
  let shown (_, subject) =
    readable subject
    && Option.for_all (fun entry -> not (String_set.mem entry withheld_entries)) subject.entry
  in
  let committed_changes = List.filter shown changes |> List.map fst in
  let last_committed_seq =
    List.fold_left
      (fun acc (change : change_entry) -> max acc change.seq)
      0
      committed_changes
  in
  Ok { report with committed_changes; last_committed_seq }

let log_path ~base_path =
  Filename.concat
    (Workspace_memory_ledger.directory ~base_path)
    "log.jsonl"

let io f =
  try f () with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | Unix.Unix_error (error, fn, arg) ->
    Error
      (Io_error
         (Printf.sprintf "%s(%s): %s" fn arg (Unix.error_message error)))
  | Sys_error detail -> Error (Io_error detail)
  | Eio.Io _ as exn -> Error (Io_error (Printexc.to_string exn))

let with_log_lock ~path f =
  let* () =
    io (fun () ->
      Fs_compat.mkdir_p (Filename.dirname path);
      Ok ())
  in
  match File_lock_eio.with_durable_lock ~lock_path:(path ^ ".lock") f with
  | Ok result -> result
  | Error lock_err ->
    Error (Io_error (File_lock_eio.durable_lock_error_to_string lock_err))

(* Appends after the last complete line and gives the log's new length. Bytes a
   crash left after that line are cut first; a failed write is taken back. *)
let append_unlocked ~path payload =
  io (fun () ->
    match
      Fs_compat.append_private_jsonl_durable_locked_with_end_offset_result path payload
    with
    | Fs_compat.Private_file_succeeded log_end
    | Fs_compat.Private_file_succeeded_with_cleanup_failure { value = log_end; _ } ->
      Ok log_end
    | Fs_compat.Private_file_failed error
    | Fs_compat.Private_file_failed_with_cleanup_failure { error; _ } ->
      Error (Io_error (Fs_compat.private_jsonl_append_error_to_string error)))

let append_record_unlocked ~path record =
  let* payload = payload_of_records [ record ] in
  append_unlocked ~path payload

let append_record ~path record =
  with_log_lock ~path (fun () ->
    let* (_ : int) = append_record_unlocked ~path record in
    Ok ())

let load_log_unlocked ~path =
  io (fun () ->
    match Fs_compat.load_file_opt path with
    | None -> Ok []
    | Some content ->
      let raw_lines = String.split_on_char '\n' content in
      (* Every committed or prepared JSONL record is written with a trailing
         '\n'. The element after the last '\n' is "" on a cleanly terminated
         file, or a cut-off partial record when a crash interrupted an append.
         Drop that trailing element so a mid-append crash leaves the batch
         in-flight rather than bricking the log, while keeping strict decoding
         for all complete lines. *)
      let complete_lines =
        match List.rev raw_lines with
        | [] -> []
        | _trailing_after_last_newline :: rev_complete -> List.rev rev_complete
      in
      let non_empty_lines =
        List.filter
          (fun line -> not (String.equal (String.trim line) ""))
          complete_lines
      in
      let rec decode_all acc = function
        | [] -> Ok (List.rev acc)
        | line :: rest ->
          let* record = record_of_json_line line in
          decode_all (record :: acc) rest
      in
      decode_all [] non_empty_lines)

let load_log ~path =
  if not (Sys.file_exists path)
  then Ok []
  else with_log_lock ~path (fun () -> load_log_unlocked ~path)

let validate_batch
    ~after_seq
    ~(header : batch_header)
    ~(changes : change_entry list) =
  let count = List.length changes in
  if String.equal (String.trim header.batch_id) "" then
    Error (Invalid_batch "batch_id must be non-blank")
  else if header.expected_changes < 0 then
    Error (Invalid_batch "expected_changes must be non-negative")
  else if count <> header.expected_changes then
    Error
      (Invalid_batch
         (Printf.sprintf
            "expected %d changes for batch %s, got %d"
            header.expected_changes
            header.batch_id
            count))
  else
    let rec check_entries prev_seq = function
      | [] -> Ok prev_seq
      | (entry : change_entry) :: rest ->
        if not (String.equal entry.batch_id header.batch_id) then
          Error
            (Invalid_batch
               (Printf.sprintf
                  "change seq %d has batch_id %s, expected %s"
                  entry.seq
                  entry.batch_id
                  header.batch_id))
        else if entry.seq <= prev_seq then
          Error
            (Invalid_batch
               (Printf.sprintf
                  "change seq %d must be strictly greater than %d"
                  entry.seq
                  prev_seq))
        else
          check_entries entry.seq rest
    in
    check_entries after_seq changes

let abort_incomplete_batches ~path ~aborted_at ~reason (_stale_report : recovery_report) =
  with_log_lock ~path (fun () ->
    let* current_records = load_log_unlocked ~path in
    let report = recover current_records in
    let rec append_all acc_aborted = function
      | [] ->
        Ok
          { report with
            incomplete_batches = []
          ; aborted_batches = List.rev acc_aborted
          }
      | (header : batch_header) :: rest ->
        let record =
          Aborted { batch_id = header.batch_id; aborted_at; reason }
        in
        let* (_ : int) = append_record_unlocked ~path record in
        append_all (header.batch_id :: acc_aborted) rest
    in
    append_all (List.rev report.aborted_batches) report.incomplete_batches)

let window ~path ~from ~previous_row_wanted =
  match
    Fs_compat.read_private_jsonl_window_locked_result path ~from ~max_rows:1 ~previous_row_wanted
  with
  | Fs_compat.Private_file_succeeded window
  | Fs_compat.Private_file_succeeded_with_cleanup_failure { value = window; _ } -> Ok window
  | Fs_compat.Private_file_failed error
  | Fs_compat.Private_file_failed_with_cleanup_failure { error; _ } ->
    Error (Io_error (Fs_compat.Private_jsonl_rows.error_to_string error))

(* [None] for a line that commits nothing. A blank line is not a record. *)
let commit_of_line line =
  if String.equal (String.trim line) "" then None
  else
    match record_of_json_line line with
    | Ok (Committed { final_seq; _ }) -> Some (Ok final_seq)
    | Ok (Prepared _ | Change _ | Aborted _) -> None
    | Error error -> Some (Error error)

(* Two reads: where the lines end, then back from there to the last [Committed]
   record or to a line that does not decode. The record's writer had checked
   [final_seq] against the commits before it, so those are not read again. *)
let last_committed_seq_unlocked ~path =
  let* log = window ~path ~from:0 ~previous_row_wanted:No_previous_row in
  match log with
  | Fs_compat.Private_jsonl_window.Window_missing -> Ok 0
  | Window_present { rows_end; _ } ->
    let* tail =
      window
        ~path
        ~from:rows_end
        ~previous_row_wanted:
          (Nearest_accepted (fun line -> Option.is_some (commit_of_line line)))
    in
    (match tail with
     | Window_present { rows_end = now; previous_row; _ } when Int.equal now rows_end ->
       (match Option.bind previous_row (fun ((_ : int), line) -> commit_of_line line) with
        | Some final_seq -> final_seq
        | None -> Ok 0)
     | Window_present _ | Window_missing ->
       Error (Io_error "the log changed while its last commit was read"))

let prepare_batch ~path ~author ~started_at ~expected_changes =
  if expected_changes < 0 then
    Error (Invalid_batch "expected_changes must be non-negative")
  else
    with_log_lock ~path (fun () ->
      let* after_seq = last_committed_seq_unlocked ~path in
      let header : batch_header =
        { batch_id = Random_id.uuid_v7 (); author; started_at; expected_changes }
      in
      let* log_end = append_record_unlocked ~path (Prepared header) in
      Ok { header; after_seq; log_end })

type standing =
  | In_flight_after of seq
  | Already_aborted
  | Not_in_flight

(* Every writer appends under the log lock, so a log as long as [prepare_batch]
   left it still ends with this batch's [Prepared] record. At any other length
   somebody wrote since, and the whole log says what became of the batch. *)
let standing_unlocked ~path (prepared : prepared) =
  match Fs_compat.file_size path with
  | Some length when Int.equal length prepared.log_end ->
    Ok (In_flight_after prepared.after_seq)
  | Some _ | None ->
    let* records = load_log_unlocked ~path in
    let report = recover records in
    let batch_id = prepared.header.batch_id in
    if
      List.exists
        (fun (h : batch_header) -> String.equal h.batch_id batch_id)
        report.incomplete_batches
    then Ok (In_flight_after report.last_committed_seq)
    else if List.exists (String.equal batch_id) report.aborted_batches then
      Ok Already_aborted
    else Ok Not_in_flight

let not_in_flight (header : batch_header) =
  Error
    (Invalid_batch
       (Printf.sprintf "batch_id %s is not an incomplete prepared batch" header.batch_id))

let commit_prepared_batch ~path (prepared : prepared) ~changes ~committed_at =
  let header = prepared.header in
  with_log_lock ~path (fun () ->
    let* standing = standing_unlocked ~path prepared in
    match standing with
    | Already_aborted | Not_in_flight -> not_in_flight header
    | In_flight_after after_seq ->
      let* final_seq = validate_batch ~after_seq ~header ~changes in
      let records =
        List.map (fun entry -> Change entry) changes
        @ [ Committed { batch_id = header.batch_id; committed_at; final_seq } ]
      in
      let* payload = payload_of_records records in
      let* (_ : int) = append_unlocked ~path payload in
      Ok final_seq)

let abort_prepared_batch ~path (prepared : prepared) ~aborted_at ~reason =
  let header = prepared.header in
  with_log_lock ~path (fun () ->
    let* standing = standing_unlocked ~path prepared in
    match standing with
    | In_flight_after _ ->
      let* (_ : int) =
        append_record_unlocked
          ~path
          (Aborted { batch_id = header.batch_id; aborted_at; reason })
      in
      Ok ()
    | Already_aborted -> Ok ()
    | Not_in_flight -> not_in_flight header)

let recover_file ~path =
  let* records = load_log ~path in
  Ok (recover records)
