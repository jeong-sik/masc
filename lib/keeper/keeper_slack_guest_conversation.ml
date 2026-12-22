let ( let* ) = Result.bind

type thread =
  | Thread of string
  | Direct_message

type sender =
  { team : Authz_types.Slack_team_id.t
  ; user : Authz_types.Slack_user_id.t
  }

type key =
  { engine_name : string
  ; team_id : string
  ; channel_id : string
  ; thread : thread
  ; sender : sender
  ; grant_id : Authz_types.Slack_guest_grant_id.t option
  }

type key_error =
  | Invalid_engine_name of string
  | Invalid_team_id of Authz_id.error
  | Invalid_channel_id of Authz_id.error
  | Invalid_thread_ts of string

let key_error_to_string = function
  | Invalid_engine_name detail -> "the Keeper name is not valid: " ^ detail
  | Invalid_team_id error -> "the Slack team id is not valid: " ^ Authz_id.error_to_string error
  | Invalid_channel_id error ->
    "the Slack channel id is not valid: " ^ Authz_id.error_to_string error
  | Invalid_thread_ts detail -> "the thread root ts is not valid: " ^ detail
;;

let thread_ts_field = "thread_ts"

let key ~engine_name ~team_id ~channel_id ~thread ~sender =
  let* engine_name =
    Keeper_id.Keeper_name.of_string engine_name
    |> Result.map Keeper_id.Keeper_name.to_string
    |> Result.map_error (fun detail -> Invalid_engine_name detail)
  in
  let* team_id =
    Authz_types.Slack_team_id.of_string team_id
    |> Result.map Authz_types.Slack_team_id.to_string
    |> Result.map_error (fun error -> Invalid_team_id error)
  in
  let* channel_id =
    Authz_types.Slack_channel_id.of_string channel_id
    |> Result.map Authz_types.Slack_channel_id.to_string
    |> Result.map_error (fun error -> Invalid_channel_id error)
  in
  let* thread =
    match thread with
    | Direct_message -> Ok Direct_message
    | Thread ts ->
      if Safe_identifier.is_portable_name ts
      then Ok (Thread ts)
      else Error (Invalid_thread_ts (Safe_identifier.portable_name_error ~field:thread_ts_field))
  in
  Ok { engine_name; team_id; channel_id; thread; sender; grant_id = None }
;;

let for_grant key ~grant_id = { key with grant_id = Some grant_id }

(* Each field with its byte length in front, so no two keys share an
   encoding: plain concatenation would make ("ab", "c") and ("a", "bc") one
   file. The tag tells a thread from a direct message, so the guest's two
   fields after it are read as the guest's. *)
let thread_tag = "thread"
let direct_message_tag = "direct_message"
let stem_hex_digits = 16

let canonical_encoding key =
  let thread_fields =
    match key.thread with
    | Thread ts -> [ thread_tag; ts ]
    | Direct_message -> [ direct_message_tag ]
  in
  [ key.engine_name; key.team_id; key.channel_id ]
  @ thread_fields
  @ [ Authz_types.Slack_team_id.to_string key.sender.team
    ; Authz_types.Slack_user_id.to_string key.sender.user
    ]
  @ (match key.grant_id with
     | None -> []
     | Some grant -> [ Authz_types.Slack_guest_grant_id.to_string grant ])
  |> List.map (fun field -> string_of_int (String.length field) ^ ":" ^ field)
  |> String.concat ""
;;

let file_stem key =
  let hex = Agent_core_sha256.(digest_string (canonical_encoding key) |> to_hex) in
  String.sub hex 0 stem_hex_digits
;;

let guests_dirname = "slack-guests"
let conversations_dirname = "conversations"
let conversation_extension = ".jsonl"

let guests_dir ~base_path ~engine_name =
  List.fold_left
    Filename.concat
    (Common.keepers_runtime_dir_of_base ~base_path)
    [ engine_name; guests_dirname ]
;;

let path ~base_path key =
  List.fold_left
    Filename.concat
    (guests_dir ~base_path ~engine_name:key.engine_name)
    [ conversations_dirname; file_stem key ^ conversation_extension ]
;;

type turn =
  { text : string
  ; ts : string
  }

type turn_error = Blank_text

let turn_error_to_string = function
  | Blank_text -> "the text of a turn must not be blank"
;;

let turn ~text ~ts =
  match String.trim text with
  | "" -> Error Blank_text
  | (_ : string) -> Ok { text; ts }
;;

type exchange =
  { guest : turn
  ; keeper : turn
  }

type row_error =
  | Not_json of string
  | Not_an_exchange
  | Invalid_turn of turn_error

let row_error_to_string = function
  | Not_json detail -> "not JSON: " ^ detail
  | Not_an_exchange ->
    "a row is an object of guest then keeper, each an object of text then ts, each a string"
  | Invalid_turn error -> turn_error_to_string error
;;

type bad_row =
  { offset : int
  ; error : row_error
  }

(* The member names are on disk: renaming one orphans every row written
   with it. *)
let turn_to_yojson { text; ts } : Yojson.Safe.t =
  `Assoc [ "text", `String text; "ts", `String ts ]
;;

let exchange_to_yojson { guest; keeper } : Yojson.Safe.t =
  `Assoc [ "guest", turn_to_yojson guest; "keeper", turn_to_yojson keeper ]
;;

let turn_of_yojson (json : Yojson.Safe.t) =
  match json with
  | `Assoc [ ("text", `String text); ("ts", `String ts) ] ->
    turn ~text ~ts |> Result.map_error (fun error -> Invalid_turn error)
  | `Assoc (_ : (string * Yojson.Safe.t) list)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error Not_an_exchange
;;

let exchange_of_yojson (json : Yojson.Safe.t) =
  match json with
  | `Assoc [ ("guest", guest); ("keeper", keeper) ] ->
    let* guest = turn_of_yojson guest in
    let* keeper = turn_of_yojson keeper in
    Ok { guest; keeper }
  | `Assoc (_ : (string * Yojson.Safe.t) list)
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    Error Not_an_exchange
;;

let exchange_of_row row =
  match Yojson.Safe.from_string row with
  | json -> exchange_of_yojson json
  | exception Yojson.Json_error detail -> Error (Not_json detail)
;;

type write_failure =
  | Append_failed of
      { error : Fs_compat.private_jsonl_append_error
      ; cleanup_failure : Fs_compat.private_jsonl_operation_failure option
      }
  | Io_failed of string

type error =
  | Write_failed of
      { path : string
      ; failure : write_failure
      }
  | Read_failed of
      { path : string
      ; detail : string
      }

let with_cleanup_failure detail = function
  | None -> detail
  | Some cleanup_failure ->
    Printf.sprintf
      "%s; descriptor settlement also failed: %s"
      detail
      (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure)
;;

let write_failure_to_string = function
  | Append_failed { error; cleanup_failure } ->
    with_cleanup_failure (Fs_compat.private_jsonl_append_error_to_string error) cleanup_failure
  | Io_failed detail -> detail
;;

let error_to_string = function
  | Write_failed { path; failure } ->
    Printf.sprintf
      "Slack guest conversation %s: the append failed: %s"
      path
      (write_failure_to_string failure)
  | Read_failed { path; detail } ->
    Printf.sprintf "Slack guest conversation %s could not be read: %s" path detail
;;

(* A committed write or a finished read stays the result when only closing
   the descriptor failed; the failure is logged. *)
let warn_settlement ~path ~operation cleanup_failure =
  Log.Keeper.warn
    "Slack guest conversation %s; descriptor settlement failed path=%s: %s"
    operation
    path
    (Fs_compat.private_jsonl_operation_failure_to_string cleanup_failure)
;;

let append ~base_path key exchange =
  let path = path ~base_path key in
  let row = Yojson.Safe.to_string (exchange_to_yojson exchange) ^ "\n" in
  let failed failure = Error (Write_failed { path; failure }) in
  match Fs_compat.append_private_jsonl_durable_locked_result path row with
  | Fs_compat.Private_file_succeeded () -> Ok ()
  | Fs_compat.Private_file_succeeded_with_cleanup_failure { value = (); cleanup_failure } ->
    warn_settlement ~path ~operation:"append" cleanup_failure;
    Ok ()
  | Fs_compat.Private_file_failed error -> failed (Append_failed { error; cleanup_failure = None })
  | Fs_compat.Private_file_failed_with_cleanup_failure { error; cleanup_failure } ->
    failed (Append_failed { error; cleanup_failure = Some cleanup_failure })
  | exception Unix.Unix_error (code, operation, argument) ->
    failed
      (Io_failed (Printf.sprintf "%s(%s): %s" operation argument (Unix.error_message code)))
  | exception Sys_error detail -> failed (Io_failed detail)
;;

let read_settled ~path ~operation ~error_to_string = function
  | Fs_compat.Private_file_succeeded value -> Ok value
  | Fs_compat.Private_file_succeeded_with_cleanup_failure { value; cleanup_failure } ->
    warn_settlement ~path ~operation cleanup_failure;
    Ok value
  | Fs_compat.Private_file_failed error ->
    Error (Read_failed { path; detail = error_to_string error })
  | Fs_compat.Private_file_failed_with_cleanup_failure { error; cleanup_failure } ->
    Error
      (Read_failed
         { path; detail = with_cleanup_failure (error_to_string error) (Some cleanup_failure) })
;;

(* One row of the file, without its line break. *)
type row =
  { offset : int
  ; bytes : string
  }

(* The rows of [rows], which starts at byte [start] of the file. Both readers
   give only '\n'-terminated rows, so the piece after the last '\n' is empty
   and is no row. *)
let rows_of ~start rows =
  let rec number offset numbered = function
    | [] | [ (_ : string) ] -> List.rev numbered
    | bytes :: rest ->
      number (offset + String.length bytes + 1) ({ offset; bytes } :: numbered) rest
  in
  number start [] (String.split_on_char '\n' rows)
;;

type recent =
  { exchanges : exchange list
  ; stopped_at : bad_row option
  }

let no_exchange = { exchanges = []; stopped_at = None }

(* Walks back from the newest row. A row past a bound, or one that does not
   decode, ends the walk, so the kept exchanges are one unbroken end of the
   conversation, oldest first. A bound is checked before decoding, so a bad
   row older than the result is never read as one. *)
let newest_within ~max_exchanges ~max_bytes rows =
  let rec walk kept count taken = function
    | [] -> { exchanges = kept; stopped_at = None }
    | row :: older ->
      let size = String.length row.bytes + 1 in
      if count >= max_exchanges || taken + size > max_bytes
      then { exchanges = kept; stopped_at = None }
      else (
        match exchange_of_row row.bytes with
        | Ok exchange -> walk (exchange :: kept) (count + 1) (taken + size) older
        | Error error ->
          { exchanges = kept; stopped_at = Some ({ offset = row.offset; error } : bad_row) })
  in
  walk [] 0 0 (List.rev rows)
;;

let recent ~base_path key ~max_exchanges ~max_bytes =
  if max_exchanges < 1 || max_bytes < 1
  then Ok no_exchange
  else (
    let path = path ~base_path key in
    let select ~start rows = newest_within ~max_exchanges ~max_bytes (rows_of ~start rows) in
    let* tail =
      Fs_compat.read_private_jsonl_tail_locked_result path ~max_bytes
      |> read_settled
           ~path
           ~operation:"tail read"
           ~error_to_string:Fs_compat.Private_jsonl_tail.error_to_string
    in
    match tail with
    | Fs_compat.Private_jsonl_tail.Tail_missing -> Ok no_exchange
    | Fs_compat.Private_jsonl_tail.Tail_present
        { rows; prefix_omitted = false; incomplete_tail = _; end_offset = _ } ->
      (* The window starts at the first byte, so it holds every row. *)
      Ok (select ~start:0 rows)
    | Fs_compat.Private_jsonl_tail.Tail_present
        { rows; prefix_omitted = true; incomplete_tail = false; end_offset } ->
      (* Without a fragment the rows end where the file ends. A row that
         starts before the window and the rows after it are more than
         [max_bytes] together, so the window holds every row that fits. *)
      Ok (select ~start:(end_offset - String.length rows) rows)
    | Fs_compat.Private_jsonl_tail.Tail_present
        { prefix_omitted = true; incomplete_tail = true; rows = _; end_offset = _ } ->
      (* The window ends at the fragment, so rows that would fit can sit just
         before it. Fs_compat has no single locked read of the [max_bytes]
         before a fragment, so the whole file is read until the next append
         cuts the fragment. *)
      let* whole =
        Fs_compat.read_private_jsonl_rows_locked_result path
        |> read_settled
             ~path
             ~operation:"read"
             ~error_to_string:Fs_compat.Private_jsonl_rows.error_to_string
      in
      (match whole with
       | Fs_compat.Private_jsonl_rows.Rows_missing -> Ok no_exchange
       | Fs_compat.Private_jsonl_rows.Rows_present { rows; rows_end = _; end_offset = _ } ->
         Ok (select ~start:0 rows)))
;;
