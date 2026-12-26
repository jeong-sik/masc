(* Imessage_chat_db — the only place that opens Messages.app's chat.db.

   The table and column names in the queries are Apple's schema, which this
   repository does not control. *)

type error =
  | Db_missing of string
  | Access_denied of string
  | Query_failed of string

let error_to_string = function
  | Db_missing path -> Printf.sprintf "chat.db not found at %s" path
  | Access_denied path ->
    Printf.sprintf
      "chat.db at %s is not readable: grant Full Disk Access in System \
       Settings > Privacy & Security > Full Disk Access"
      path
  | Query_failed detail -> Printf.sprintf "chat.db read failed: %s" detail
;;

type inbound_row =
  { rowid : int
  ; text : string
  ; sent_at_unix : float
  ; service : string
  ; sender : string
  ; chat_guid : string
  ; chat_identifier : string
  ; display_name : string
  }

(* 2001-01-01T00:00:00Z in Unix seconds. Apple's Core Data epoch. *)
let apple_epoch_unix = 978_307_200.

let apple_ns_to_unix ns = apple_epoch_unix +. (Int64.to_float ns /. 1e9)

let redact_chat_guid raw =
  let value = String.trim raw in
  if String.equal value "" then ""
  else
    match List.rev (String.split_on_char ';' value) with
    | _addressable_tail :: rev_prefix when rev_prefix <> [] ->
      String.concat ";" (List.rev rev_prefix) ^ ";[redacted]"
    | _ -> "[redacted]"
;;

let default_db_path () = Env_config_imessage.chat_db_path ()

let typedstream_magic = "\x04\x0bstreamtyped"
let nsstring_marker = "NSString"
let nsstring_value_prefix = "\x84\x01\x2b"
let typedstream_end = '\x86'
let object_replacement_utf8 = "\xef\xbf\xbc"

let find_sub ~haystack ~needle ~from =
  let hlen = String.length haystack in
  let nlen = String.length needle in
  if nlen = 0 then Some from
  else if from < 0 || from + nlen > hlen then None
  else
    let rec matches pos offset =
      offset = nlen
      || (Char.equal haystack.[pos + offset] needle.[offset]
          && matches pos (offset + 1))
    in
    let rec scan pos =
      if pos + nlen > hlen then None
      else if matches pos 0 then Some pos
      else scan (pos + 1)
    in
    scan from
;;

let strip_object_replacement s =
  let len = String.length s in
  let needle_len = String.length object_replacement_utf8 in
  match find_sub ~haystack:s ~needle:object_replacement_utf8 ~from:0 with
  | None -> s, false
  | Some first ->
    let buf = Buffer.create len in
    let rec copy from =
      match find_sub ~haystack:s ~needle:object_replacement_utf8 ~from with
      | None -> Buffer.add_substring buf s from (len - from)
      | Some idx ->
        Buffer.add_substring buf s from (idx - from);
        copy (idx + needle_len)
    in
    Buffer.add_substring buf s 0 first;
    copy (first + needle_len);
    Buffer.contents buf, true
;;

let normalize_message_text raw =
  if not (String.is_valid_utf_8 raw) then None
  else
    let cleaned, stripped = strip_object_replacement raw in
    if String.equal (String.trim cleaned) "" then None
    else Some (if stripped then String.trim cleaned else cleaned)
;;

(* NeXT/Apple typedstream compact integer length following [0x84 0x01 0x2b]:
   - 0x00..0x7f : 1-byte unsigned length
   - 0x81       : 2-byte little-endian length (normally 128..32767)
   - 0x82       : 4-byte little-endian positive length (normally 32768+) *)
let decode_typedstream_length blob pos =
  let total = String.length blob in
  if pos >= total then None
  else
    let tag = Char.code blob.[pos] in
    if tag < 0x80 then Some (tag, pos + 1)
    else if tag = 0x81 then
      if pos + 3 > total then None
      else
        let lo = Char.code blob.[pos + 1] in
        let hi = Char.code blob.[pos + 2] in
        Some (lo lor (hi lsl 8), pos + 3)
    else if tag = 0x82 then
      if pos + 5 > total then None
      else
        let b0 = Char.code blob.[pos + 1] in
        let b1 = Char.code blob.[pos + 2] in
        let b2 = Char.code blob.[pos + 3] in
        let b3 = Char.code blob.[pos + 4] in
        if b3 >= 0x80 then None
        else
          let len = b0 lor (b1 lsl 8) lor (b2 lsl 16) lor (b3 lsl 24) in
          Some (len, pos + 5)
    else None
;;

let extract_attributed_body_text blob =
  if not (String.starts_with ~prefix:typedstream_magic blob) then None
  else
    let total = String.length blob in
    let magic_len = String.length typedstream_magic in
    match find_sub ~haystack:blob ~needle:nsstring_marker ~from:magic_len with
    | None -> None
    | Some ns_pos ->
      let prefix_len = String.length nsstring_value_prefix in
      let from = ns_pos + String.length nsstring_marker in
      (* Only the first NSString can supply the body. Later strings may be
         dictionary keys, even when the primary frame is malformed. *)
      (match find_sub ~haystack:blob ~needle:nsstring_value_prefix ~from with
       | None -> None
       | Some prefix_pos ->
         if Option.exists (fun pos -> pos < prefix_pos)
              (String.index_from_opt blob from typedstream_end)
         then None
         else
           match decode_typedstream_length blob (prefix_pos + prefix_len) with
           | Some (payload_len, payload_start)
             when payload_len >= 0
                  && payload_len <= total - payload_start - 1
                  && Char.equal blob.[payload_start + payload_len] typedstream_end ->
             normalize_message_text (String.sub blob payload_start payload_len)
           | Some _ | None -> None)
;;

let poll_batch_limit = 100

(* Excludes outbound messages, Tapbacks/stickers (associated_message_type <> 0)
   and rows carrying neither text nor attributedBody. No service is left out:
   an iPhone forwards its texts into the same table, and the binding of the
   conversation already decides whose messages a Keeper gets. The LIMIT bounds
   one page; [read_new] scans past pages whose rows all decode to empty
   bodies. *)
let poll_sql =
  {sql|
SELECT DISTINCT
    m.ROWID,
    m.text,
    m.attributedBody,
    m.date,
    m.service,
    h.id AS handle_id,
    c.guid AS chat_guid,
    c.chat_identifier,
    c.display_name
FROM message m
LEFT JOIN handle h ON m.handle_id = h.ROWID
LEFT JOIN chat_message_join cmj ON m.ROWID = cmj.message_id
LEFT JOIN chat c ON cmj.chat_id = c.ROWID
WHERE m.ROWID > ?
  AND m.is_from_me = 0
  AND coalesce(m.associated_message_type, 0) = 0
  AND (
    (m.text IS NOT NULL AND m.text != '')
    OR m.attributedBody IS NOT NULL
  )
ORDER BY m.ROWID ASC
LIMIT ?
|sql}
;;

(* Messages stores the account's own addresses with an "E:"/"P:" kind prefix
   (email / phone). A note-to-self chat is one whose identifier equals one of
   those addresses with the prefix stripped. *)
let self_chat_sql =
  {sql|
WITH own_aliases AS (
    SELECT DISTINCT
        trim(
            CASE
                WHEN account_login LIKE 'E:%' OR account_login LIKE 'P:%'
                    THEN substr(account_login, 3)
                ELSE account_login
            END
        ) AS alias
    FROM chat
    WHERE service_name = 'iMessage'
      AND account_login IS NOT NULL
      AND trim(account_login) != ''
),
self_chats AS (
    SELECT
        c.guid AS chat_guid,
        max(coalesce(m.date, 0)) AS last_date,
        count(m.ROWID) AS msg_count
    FROM chat c
    JOIN own_aliases a ON c.chat_identifier = a.alias
    LEFT JOIN chat_message_join cmj ON c.ROWID = cmj.chat_id
    LEFT JOIN message m ON m.ROWID = cmj.message_id
    WHERE c.service_name = 'iMessage'
    GROUP BY c.ROWID
)
SELECT chat_guid
FROM self_chats
WHERE trim(chat_guid) != ''
ORDER BY last_date DESC, msg_count DESC
LIMIT 1
|sql}
;;

(* Full Disk Access shows up as EPERM from access(2), which is a typed answer.
   Reading it here rather than matching on SQLite's message keeps the denial
   distinguishable from every other way an open can fail. *)
let check_access ~db_path =
  (* An inaccessible parent also makes Sys.file_exists return false. Keep
     the OS error so a permission denial never becomes a missing database. *)
  match Unix.access db_path [ Unix.R_OK ] with
  | () -> Ok ()
  | exception Unix.Unix_error (error, _, _) ->
      match System_error_class.errno_of_unix_error error with
      | Enoent -> Error (Db_missing db_path)
      | Other_errno code when code = Unix.ENOTDIR -> Error (Db_missing db_path)
      | Eacces | Eperm -> Error (Access_denied db_path)
      | Emfile | Enfile | Enospc | Econnrefused | Etimedout | Epipe
      | Eaddrinuse | Eaddrnotavail | Other_errno _ -> Error (Query_failed (Unix.error_message error))
;;

(* Messages owns chat.db; it opens through
   Sqlite_file.open_reader as External (#36195). *)
let with_db ~db_path f =
  match check_access ~db_path with
  | Error denial -> Error denial
  | Ok () -> (
    match Sqlite_file.open_reader Sqlite_file.External db_path with
    | Error detail -> Error (Query_failed ("open: " ^ detail))
    | Ok db ->
      let close_db () =
        (* The statement is finalized inside [f]; if it were not, this returns
           false and the handle leaks rather than the error being hidden. *)
        if not (Sqlite3.db_close db) then
          Log.Gate.warn "imessage: chat.db handle still had live statements"
      in
      (match f db with
       | result ->
         close_db ();
         result
       | exception Sqlite3.Error detail ->
         close_db ();
         Error (Query_failed detail)
       | exception exn ->
         let backtrace = Printexc.get_raw_backtrace () in
         (try close_db () with
          | Sqlite3.Error _ -> ());
         Printexc.raise_with_backtrace exn backtrace))
;;

let with_statement db sql f =
  match Sqlite3.prepare db sql with
  | exception Sqlite3.Error detail -> Error (Query_failed ("prepare: " ^ detail))
  | stmt ->
    let finalize_stmt () =
      match Sqlite3.finalize stmt with
      | rc -> Sqlite3.Rc.is_success rc
      | exception Sqlite3.Error _ -> false
    in
    (match f stmt with
     | result ->
       let finalized = finalize_stmt () in
       (match result with
        | Error _ as error -> error
        | Ok _ when not finalized -> Error (Query_failed "finalize statement")
        | Ok _ as ok -> ok)
     | exception Sqlite3.Error detail ->
       ignore (finalize_stmt () : bool);
       Error (Query_failed detail)
     | exception exn ->
       let backtrace = Printexc.get_raw_backtrace () in
       ignore (finalize_stmt () : bool);
       Printexc.raise_with_backtrace exn backtrace)
;;

let check_poll_schema ~db_path =
  with_db ~db_path (fun db -> with_statement db poll_sql (fun _ -> Ok ()))
;;

(* [Sqlite3.Rc.t] carries 31 constructors, so a three-arm pattern match needs a
   catch-all and trips this library's fragile-match ratchet. Comparing against
   the two codes that mean something here says the same thing without asking
   the compiler to police an external vocabulary we do not own. *)
let fold_rows stmt ~decode =
  let rec loop acc =
    let rc = Sqlite3.step stmt in
    if rc = Sqlite3.Rc.ROW then loop (decode stmt :: acc)
    else if rc = Sqlite3.Rc.DONE then Ok (List.rev acc)
    else Error (Query_failed ("step: " ^ Sqlite3.Rc.to_string rc))
  in
  loop []
;;

type raw_row =
  { raw_rowid : int
  ; raw_text : string option
  ; raw_attributed_body : string option
  ; raw_sent_at_unix : float
  ; raw_service : string
  ; raw_sender : string
  ; raw_chat_guid : string
  ; raw_chat_identifier : string
  ; raw_display_name : string
  }

let column_text_opt stmt idx =
  match Sqlite3.column stmt idx with
  | Sqlite3.Data.TEXT s -> Some s
  | Sqlite3.Data.NONE | Sqlite3.Data.NULL | Sqlite3.Data.INT _
  | Sqlite3.Data.FLOAT _ | Sqlite3.Data.BLOB _ -> None
;;

let column_blob_opt stmt idx =
  match Sqlite3.column stmt idx with
  | Sqlite3.Data.BLOB s -> Some s
  | Sqlite3.Data.NONE | Sqlite3.Data.NULL | Sqlite3.Data.INT _
  | Sqlite3.Data.FLOAT _ | Sqlite3.Data.TEXT _ -> None
;;

let decode_raw_row stmt : raw_row =
  { raw_rowid = Sqlite3.column_int stmt 0
  ; raw_text = column_text_opt stmt 1
  ; raw_attributed_body = column_blob_opt stmt 2
  ; raw_sent_at_unix = apple_ns_to_unix (Sqlite3.column_int64 stmt 3)
  ; raw_service = Sqlite3.column_text stmt 4
  ; raw_sender = Sqlite3.column_text stmt 5
  ; raw_chat_guid = Sqlite3.column_text stmt 6
  ; raw_chat_identifier = Sqlite3.column_text stmt 7
  ; raw_display_name = Sqlite3.column_text stmt 8
  }
;;

let inbound_row_of_raw (raw : raw_row) : inbound_row option =
  let resolved_text =
    match Option.bind raw.raw_text normalize_message_text with
    | Some _ as plain -> plain
    | None -> Option.bind raw.raw_attributed_body extract_attributed_body_text
  in
  Option.map
    (fun text : inbound_row ->
       { rowid = raw.raw_rowid
       ; text
       ; sent_at_unix = raw.raw_sent_at_unix
       ; service = raw.raw_service
       ; sender = raw.raw_sender
       ; chat_guid = raw.raw_chat_guid
       ; chat_identifier = raw.raw_chat_identifier
       ; display_name = raw.raw_display_name
       })
    resolved_text
;;

let read_batch db ~after_rowid =
  with_statement db poll_sql (fun stmt ->
    let rc =
      Sqlite3.bind stmt 1 (Sqlite3.Data.INT (Int64.of_int after_rowid))
    in
    if not (Sqlite3.Rc.is_success rc) then
      Error (Query_failed ("bind cursor: " ^ Sqlite3.Rc.to_string rc))
    else
      let limit = Sqlite3.bind stmt 2 (Sqlite3.Data.INT (Int64.of_int poll_batch_limit)) in
      if not (Sqlite3.Rc.is_success limit) then
        Error (Query_failed ("bind limit: " ^ Sqlite3.Rc.to_string limit))
      else fold_rows stmt ~decode:decode_raw_row)
;;

type poll_batch =
  { rows : inbound_row list
  ; scanned_through : int
  }

let read_new_batch ~db_path ~after_rowid =
  with_db ~db_path (fun db ->
    let rec scan cur =
      match read_batch db ~after_rowid:cur with
      | Error _ as err -> err
      | Ok raw_rows ->
        let rows = List.filter_map inbound_row_of_raw raw_rows in
        let scanned_through =
          List.fold_left (fun acc r -> max acc r.raw_rowid) cur raw_rows
        in
        if List.is_empty rows && List.length raw_rows = poll_batch_limit && scanned_through > cur
        then scan scanned_through
        else Ok { rows; scanned_through }
    in
    scan after_rowid)
;;

let read_new ~db_path ~after_rowid =
  Result.map (fun batch -> batch.rows) (read_new_batch ~db_path ~after_rowid)
;;

(* A trailing run of skipped bodies can advance the cursor only after all
   earlier messages have been handled and their positions persisted. *)
let process_batch ~cursor ~handle ~persist (batch : poll_batch) =
  let rec loop cursor = function
    | [] ->
      if batch.scanned_through > cursor then advance cursor batch.scanned_through []
      else cursor, None
    | (row : inbound_row) :: rest ->
      (match handle row with
       | Error reason -> cursor, Some reason
       | Ok () -> advance cursor row.rowid rest)
  and advance cursor next rest =
    match persist next with
    | Error detail -> cursor, Some ("cursor write failed: " ^ detail)
    | Ok () -> loop next rest
  in
  loop cursor batch.rows
;;

let resolve_self_chat_guid ~db_path =
  with_db ~db_path (fun db ->
    with_statement db self_chat_sql (fun stmt ->
      let rc = Sqlite3.step stmt in
      if rc = Sqlite3.Rc.ROW then (
        let guid = String.trim (Sqlite3.column_text stmt 0) in
        Ok (if String.equal guid "" then None else Some guid))
      else if rc = Sqlite3.Rc.DONE then Ok None
      else Error (Query_failed ("step: " ^ Sqlite3.Rc.to_string rc))))
;;
