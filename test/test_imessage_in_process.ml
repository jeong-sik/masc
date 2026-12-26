(* The parts of the iMessage connector that do not need a Mac.

   Only two things in this connector actually touch macOS: opening
   Messages.app's SQLite file, and spawning osascript. Everything else — which
   rows count as inbound, how Apple's clock converts, what argv is handed to
   the child, when the cursor advances — is ordinary code, and this suite
   proves it against a fixture database on any platform. That split is the
   reason the connector could move in-process at all: this repository has no
   macOS CI runner (0 of 34 [runs-on] declarations), so anything that could
   only be checked on a Mac would ship unchecked. *)

open Alcotest
module Db = Imessage_chat_db
module Gw = Server_imessage_in_process_gateway

let contains haystack needle =
  let n = String.length needle and h = String.length haystack in
  let rec at i =
    i + n <= h && (String.equal (String.sub haystack i n) needle || at (i + 1))
  in
  n = 0 || at 0
;;

let temp_counter = ref 0

let with_temp_db f =
  incr temp_counter;
  let path =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "imessage-fixture-%d-%06d.db" (Unix.getpid ()) !temp_counter)
  in
  Fun.protect
    ~finally:(fun () -> if Sys.file_exists path then Sys.remove path)
    (fun () -> f path)
;;

(* Build a realistic Apple NSArchiver/typedstream BLOB for [attributedBody],
   matching the macOS Ventura/Sonoma/Sequoia/Tahoe wire layout. *)
let encode_typedstream_length ?(force_u32 = false) len =
  if (not force_u32) && len < 0x80 then String.make 1 (Char.chr len)
  else if (not force_u32) && len <= 0x7fff then
    let b = Bytes.create 3 in
    Bytes.set b 0 '\x81';
    Bytes.set b 1 (Char.chr (len land 0xff));
    Bytes.set b 2 (Char.chr ((len lsr 8) land 0xff));
    Bytes.to_string b
  else
    let b = Bytes.create 5 in
    Bytes.set b 0 '\x82';
    Bytes.set b 1 (Char.chr (len land 0xff));
    Bytes.set b 2 (Char.chr ((len lsr 8) land 0xff));
    Bytes.set b 3 (Char.chr ((len lsr 16) land 0xff));
    Bytes.set b 4 (Char.chr ((len lsr 24) land 0xff));
    Bytes.to_string b
;;

let encode_attributed_body ?(force_u32 = false) ?trailing_attr_key text =
  let header =
    "\x04\x0bstreamtyped\x81\xe8\x03\x84\x01@\x84\x84\x84\x12\
     NSAttributedString\x00\x84\x84\x08NSObject\x00\x85\x92\x84\x84\x84\x08\
     NSString\x01\x94\x84\x01+"
  in
  let body = encode_typedstream_length ~force_u32 (String.length text) ^ text ^ "\x86" in
  let trailer =
    match trailing_attr_key with
    | None -> "\x84\x02iI\x01\x05\x92\x86"
    | Some key ->
      "\x84\x02iI\x01\x05\x92\x84\x84\x84\x0cNSDictionary\x00\x94\x84\x01+\
       " ^ encode_typedstream_length (String.length key) ^ key ^ "\x86\x86"
  in
  header ^ body ^ trailer
;;

let insert_attributed_row db ~rowid ~blob ~date ~chat_id ~handle_id
    ?(associated_message_type = 0) () =
  let stmt =
    Sqlite3.prepare db
      "INSERT INTO message (ROWID, text, attributedBody, date, is_from_me, \
       service, handle_id, associated_message_type) VALUES (?, NULL, ?, ?, 0, \
       'iMessage', ?, ?)"
  in
  let check_rc label rc =
    if not (Sqlite3.Rc.is_success rc) then
      failf "%s failed: %s (%s)" label (Sqlite3.Rc.to_string rc)
        (Sqlite3.errmsg db)
  in
  check_rc "bind rowid" (Sqlite3.bind stmt 1 (Sqlite3.Data.INT (Int64.of_int rowid)));
  check_rc "bind blob" (Sqlite3.bind stmt 2 (Sqlite3.Data.BLOB blob));
  check_rc "bind date" (Sqlite3.bind stmt 3 (Sqlite3.Data.INT date));
  check_rc "bind handle" (Sqlite3.bind stmt 4 (Sqlite3.Data.INT (Int64.of_int handle_id)));
  check_rc "bind assoc"
    (Sqlite3.bind stmt 5 (Sqlite3.Data.INT (Int64.of_int associated_message_type)));
  let step_rc = Sqlite3.step stmt in
  let fin_rc = Sqlite3.finalize stmt in
  if step_rc <> Sqlite3.Rc.DONE then
    failf "insert attributed row step failed: %s" (Sqlite3.Rc.to_string step_rc);
  check_rc "finalize insert" fin_rc;
  let join_rc =
    Sqlite3.exec db
      (Printf.sprintf
         "INSERT INTO chat_message_join (chat_id, message_id) VALUES (%d, %d)"
         chat_id rowid)
  in
  check_rc "join attributed row" join_rc
;;

(* The columns the two queries actually read, with Apple's names. A fixture
   rather than a captured chat.db: the real one is 240MB of personal
   correspondence and cannot go in a repository. *)
let create_fixture path =
  let db = Sqlite3.db_open path in
  let exec sql =
    let rc = Sqlite3.exec db sql in
    if not (Sqlite3.Rc.is_success rc) then
      failf "fixture setup failed: %s (%s)" (Sqlite3.Rc.to_string rc)
        (Sqlite3.errmsg db)
  in
  exec "CREATE TABLE handle (ROWID INTEGER PRIMARY KEY, id TEXT, service TEXT)";
  exec
    "CREATE TABLE chat (ROWID INTEGER PRIMARY KEY, guid TEXT, chat_identifier \
     TEXT, display_name TEXT, service_name TEXT, account_login TEXT)";
  exec
    "CREATE TABLE message (ROWID INTEGER PRIMARY KEY, text TEXT, \
     attributedBody BLOB, date INTEGER, is_from_me INTEGER, service TEXT, \
     handle_id INTEGER, associated_message_type INTEGER)";
  exec "CREATE TABLE chat_message_join (chat_id INTEGER, message_id INTEGER)";
  exec
    "INSERT INTO handle (ROWID, id, service) VALUES \
     (1, 'friend@example.com', 'iMessage'), (2, '+821012345678', 'iMessage')";
  exec
    "INSERT INTO chat (ROWID, guid, chat_identifier, display_name, \
     service_name, account_login) VALUES \
     (1, 'iMessage;-;friend@example.com', 'friend@example.com', '', \
     'iMessage', 'E:me@example.com'), \
     (2, 'iMessage;+;chat42', 'chat42', 'Lunch crew', 'iMessage', \
     'E:me@example.com'), \
     (3, 'iMessage;-;me@example.com', 'me@example.com', '', 'iMessage', \
     'E:me@example.com'), \
     (4, 'SMS;-;+821012345678', '+821012345678', '', 'SMS', \
     'P:+821055556666')";
  (* 1 inbound; 2 outbound; 3 empty; 4 NULL text & NULL attributedBody; 5 a
     text the iPhone forwarded; 6 inbound, group; 7 Tapback add (Liked 2001);
     8 Tapback remove (3000); 9 Tapback emoji (2006); 10 Sticker (1000). *)
  exec
    "INSERT INTO message (ROWID, text, attributedBody, date, is_from_me, \
     service, handle_id, associated_message_type) VALUES \
     (1, 'hello', NULL, 1000000000, 0, 'iMessage', 1, 0), \
     (2, 'my own reply', NULL, 2000000000, 1, 'iMessage', 1, 0), \
     (3, '', NULL, 3000000000, 0, 'iMessage', 1, 0), \
     (4, NULL, NULL, 4000000000, 0, 'iMessage', 1, 0), \
     (5, 'texted not imessaged', NULL, 5000000000, 0, 'SMS', 2, 0), \
     (6, 'second one', NULL, 6000000000, 0, 'iMessage', 2, NULL), \
     (7, 'Liked \"hello\"', NULL, 7000000000, 0, 'iMessage', 1, 2001), \
     (8, 'Removed a heart from \"hello\"', NULL, 8000000000, 0, 'iMessage', 1, 3000), \
     (9, 'Reacted 🎉 to \"hello\"', NULL, 9000000000, 0, 'iMessage', 1, 2006), \
     (10, 'sticker', NULL, 10000000000, 0, 'iMessage', 1, 1000)";
  exec
    "INSERT INTO chat_message_join (chat_id, message_id) VALUES \
     (1, 1), (1, 2), (1, 3), (1, 4), (4, 5), (2, 6), (1, 7), (1, 8), (1, 9), (1, 10)";
  (* 11 attachment-only attributedBody (U+FFFC with trailing attr key);
     12 attributedBody-only Korean UTF-8 message (macOS Ventura+ format);
     13 Tapback stored in attributedBody (must also be excluded). *)
  insert_attributed_row db ~rowid:11
    ~blob:(encode_attributed_body ~trailing_attr_key:"__kIMMessagePartAttributeName" "\xef\xbf\xbc")
    ~date:11_000_000_000L ~chat_id:1 ~handle_id:1 ();
  insert_attributed_row db ~rowid:12
    ~blob:(encode_attributed_body "\xef\xbf\xbc 안녕하세요 Keeper 🚀")
    ~date:12_000_000_000L ~chat_id:1 ~handle_id:1 ();
  insert_attributed_row db ~rowid:13
    ~blob:(encode_attributed_body "Loved \"hello\"")
    ~date:13_000_000_000L ~chat_id:1 ~handle_id:1 ~associated_message_type:2000 ();
  if not (Sqlite3.db_close db) then failf "fixture db did not close"
;;

let test_apple_epoch_conversion () =
  (* 2001-01-01T00:00:00Z is 978307200 in Unix seconds, and [message.date]
     counts nanoseconds from there. *)
  check (float 0.000001) "the epoch itself" 978307200. (Db.apple_ns_to_unix 0L);
  check (float 0.000001) "one second in" 978307201.
    (Db.apple_ns_to_unix 1_000_000_000L)
;;

let test_redaction_keeps_the_routing_prefix () =
  check string "one-to-one chat" "iMessage;-;[redacted]"
    (Db.redact_chat_guid "iMessage;-;friend@example.com");
  check string "group chat" "iMessage;+;[redacted]"
    (Db.redact_chat_guid "iMessage;+;chat42");
  check string "nothing to split on is redacted whole" "[redacted]"
    (Db.redact_chat_guid "bare");
  check string "empty stays empty" "" (Db.redact_chat_guid "   ")
;;

let test_missing_database_is_not_a_denial () =
  (* The two have different fixes — install nothing vs. grant Full Disk Access
     — so they are different constructors rather than one "unavailable". *)
  match Db.check_access ~db_path:"/nonexistent/chat.db" with
  | Error (Db.Db_missing path) -> check string "carries the path it tried"
                                    "/nonexistent/chat.db" path
  | Error other -> failf "expected Db_missing, got %s" (Db.error_to_string other)
  | Ok () -> fail "a nonexistent database reported readable"
;;

let test_check_poll_schema () =
  with_temp_db (fun path ->
    let check_db () = Db.check_poll_schema ~db_path:path in
    (match check_db () with
     | Error (Db.Db_missing _) -> ()
     | _ -> fail "a missing database is not created");
    check bool "no file created by a check" false (Sys.file_exists path);
    create_fixture path;
    check bool "current polling statement prepares" true (Result.is_ok (check_db ()));
    let db = Sqlite3.db_open path in
    let rc = Sqlite3.exec db "DROP TABLE handle" in
    check bool "fixture closed" true (Sqlite3.db_close db);
    check bool "incompatible schema" true (Sqlite3.Rc.is_success rc);
    (match check_db () with
     | Error (Db.Query_failed _) -> ()
     | _ -> fail "file access alone does not establish a usable schema"))
;;

let test_inaccessible_database_directory () =
  with_temp_db (fun dir ->
    Unix.mkdir dir 0o700;
    let db_path = Filename.concat dir "chat.db" in
    Fun.protect ~finally:(fun () ->
      Unix.chmod dir 0o700;
      if Sys.file_exists db_path then Sys.remove db_path;
      Unix.rmdir dir)
      (fun () ->
        create_fixture db_path;
        Unix.chmod dir 0o600;
        match Unix.access db_path [Unix.R_OK] with
        | () -> check bool "privileged reader" true (Result.is_ok (Db.check_access ~db_path))
        | exception Unix.Unix_error ((Unix.EACCES | Unix.EPERM), _, _) ->
            match Db.check_poll_schema ~db_path with
            | Error (Db.Access_denied _) -> ()
            | _ -> fail "an inaccessible parent was mistaken for a missing database"))
;;

(* The branch that actually fires on a Mac without Full Disk Access, and the
   only reason [Access_denied] is a separate constructor. Written as "the
   module agrees with the OS" rather than "the module says denied", because a
   CI runner that happens to be root can read a mode-000 file and a test that
   asserted the verdict outright would be lying about what it proved. *)
let test_access_verdict_matches_the_os () =
  incr temp_counter;
  let path =
    Filename.concat (Filename.get_temp_dir_name ())
      (Printf.sprintf "imessage-unreadable-%d-%06d.db" (Unix.getpid ())
         !temp_counter)
  in
  let oc = open_out path in
  output_string oc "not really a database";
  close_out oc;
  Unix.chmod path 0o000;
  Fun.protect
    ~finally:(fun () ->
      Unix.chmod path 0o600;
      Sys.remove path)
    (fun () ->
      let os_says_readable =
        match Unix.access path [ Unix.R_OK ] with
        | () -> true
        | exception Unix.Unix_error _ -> false
      in
      match Db.check_access ~db_path:path, os_says_readable with
      | Ok (), true -> ()
      | Error (Db.Access_denied reported), false ->
        check string "the denial names the file the operator has to grant"
          path reported
      | Ok (), false -> fail "the OS refuses the read and check_access allowed it"
      | Error other, true ->
        failf "the OS allows the read and check_access refused it (%s)"
          (Db.error_to_string other)
      | Error other, false ->
        failf "expected Access_denied, got %s" (Db.error_to_string other))
;;

let test_attributed_body_decoder () =
  (* 1-byte length (< 0x80) including multibyte UTF-8. *)
  let short_utf8 = "안녕 MASC 🤖" in
  check (option string) "decodes short UTF-8 attributedBody" (Some short_utf8)
    (Db.extract_attributed_body_text (encode_attributed_body short_utf8));
  (* 2-byte little-endian length (0x81 tag, >= 128 bytes). *)
  let medium = String.make 260 'a' ^ " 끝" in
  check (option string) "decodes 0x81 u16 length attributedBody" (Some medium)
    (Db.extract_attributed_body_text (encode_attributed_body medium));
  (* 4-byte little-endian length (0x82 tag). *)
  let u32_body = "explicit 32-bit length body" in
  check (option string) "decodes 0x82 u32 length attributedBody" (Some u32_body)
    (Db.extract_attributed_body_text
       (encode_attributed_body ~force_u32:true u32_body));
  (* Inline attachment placeholder U+FFFC is stripped while preserving text. *)
  check (option string) "strips U+FFFC around text" (Some "check this photo")
    (Db.extract_attributed_body_text
       (encode_attributed_body "\xef\xbf\xbc check this photo"));
  (* Attachment-only U+FFFC must NOT fall through to trailing NSDictionary keys. *)
  check (option string) "attachment-only returns None without leaking attr keys"
    None
    (Db.extract_attributed_body_text
       (encode_attributed_body
          ~trailing_attr_key:"__kIMFileTransferGUIDAttributeName" "\xef\xbf\xbc"));
  (* Malformed / truncated / wrong magic / invalid UTF-8 blobs return None. *)
  check (option string) "wrong magic rejected" None
    (Db.extract_attributed_body_text "not-streamtyped NSString\x84\x01+\x02hi\x86");
  check (option string) "missing 0x86 terminator rejected" None
    (Db.extract_attributed_body_text
       "\x04\x0bstreamtyped\x00NSString\x01\x94\x84\x01+\x05hello\x00");
  check (option string) "truncated length rejected" None
    (Db.extract_attributed_body_text
       "\x04\x0bstreamtyped\x00NSString\x01\x94\x84\x01+\x81\x10");
  check (option string) "invalid UTF-8 rejected" None
    (Db.extract_attributed_body_text (encode_attributed_body "\xff\xfe\xfd"));
  List.iter
    (fun len ->
       let text = String.make len 'x' in
       check bool "preserves the body across compact length boundaries" true
         (Db.extract_attributed_body_text (encode_attributed_body text) = Some text))
    [ 127; 128; 32767; 32768 ];
  let with_key = encode_attributed_body ~trailing_attr_key:"__kIMMessagePartAttributeName" in
  let damaged offset byte =
    let body = Bytes.of_string (with_key "hi") in
    let stop = Bytes.index body '\x86' in
    Bytes.set body (stop - offset) byte;
    Bytes.to_string body
  in
  List.iter
    (fun (label, body) -> check (option string) label None (Db.extract_attributed_body_text body))
    [ "invalid UTF-8 before an attribute", with_key "\xff\xfe"
    ; "missing terminator before an attribute", damaged 0 '\000'
    ; "unknown length tag before an attribute", damaged 3 '\x83'
    ; "missing prefix before an attribute", damaged 4 '\000'
    ]
;;

let test_poll_selects_only_inbound_messages () =
  with_temp_db @@ fun path ->
  create_fixture path;
  match Db.read_new ~db_path:path ~after_rowid:0 with
  | Error e -> failf "read_new failed: %s" (Db.error_to_string e)
  | Ok rows ->
    check (list int)
      "own replies, empty bodies, NULL text, Tapbacks, stickers and \
       attachment-only blobs are excluded; attributedBody rows are decoded"
      [ 1; 5; 6; 12 ]
      (List.map (fun (r : Db.inbound_row) -> r.rowid) rows);
    (match rows with
     | [ first; text; group; decoded ] ->
       check string "sender comes from the handle" "friend@example.com"
         first.sender;
       check string "chat identifier is the binding key" "friend@example.com"
         first.chat_identifier;
       check string "chat guid addresses the reply"
         "iMessage;-;friend@example.com" first.chat_guid;
       check string "one-to-one chats have no display name" "" first.display_name;
       check string "a text is bound by the bare number" "+821012345678"
         text.chat_identifier;
       check string "a text is answered in its own conversation"
         "SMS;-;+821012345678" text.chat_guid;
       check string "group chats do" "Lunch crew" group.display_name;
       check (float 0.000001) "date is converted, not passed through"
         (978307200. +. 1.) first.sent_at_unix;
       check string "attributedBody row decodes UTF-8 and strips U+FFFC"
         "안녕하세요 Keeper 🚀" decoded.text
     | _ -> fail "expected exactly four rows")
;;

(* The binding of a conversation decides whose messages a Keeper gets, so the
   poll leaves no service out, not even one that Apple adds later. *)
let test_poll_reads_every_service () =
  with_temp_db @@ fun path ->
  create_fixture path;
  let db = Sqlite3.db_open path in
  let exec sql =
    let rc = Sqlite3.exec db sql in
    if not (Sqlite3.Rc.is_success rc) then
      failf "insert texts failed: %s (%s)" (Sqlite3.Rc.to_string rc)
        (Sqlite3.errmsg db)
  in
  exec
    "INSERT INTO message (ROWID, text, attributedBody, date, is_from_me, \
     service, handle_id, associated_message_type) VALUES \
     (14, 'over RCS', NULL, 14000000000, 0, 'RCS', 2, 0), \
     (15, 'my own text', NULL, 15000000000, 1, 'SMS', 2, 0), \
     (16, 'Liked a text', NULL, 16000000000, 0, 'RCS', 2, 2001), \
     (17, 'a service this code does not know', NULL, 17000000000, 0, \
     'Next', 2, 0), \
     (18, 'a row that names no service', NULL, 18000000000, 0, NULL, 2, 0)";
  exec
    "INSERT INTO chat_message_join (chat_id, message_id) VALUES \
     (4, 14), (4, 15), (4, 16), (4, 17), (4, 18)";
  if not (Sqlite3.db_close db) then failf "fixture db did not close";
  match Db.read_new ~db_path:path ~after_rowid:12 with
  | Error e -> failf "read_new failed: %s" (Db.error_to_string e)
  | Ok rows ->
    check
      (list (pair int string))
      "each inbound message comes with the word Messages.app stored"
      [ 14, "RCS"; 17, "Next"; 18, "" ]
      (List.map (fun (r : Db.inbound_row) -> r.rowid, r.service) rows)
;;

let test_cursor_excludes_what_was_delivered () =
  with_temp_db @@ fun path ->
  create_fixture path;
  match Db.read_new ~db_path:path ~after_rowid:1 with
  | Error e -> failf "read_new failed: %s" (Db.error_to_string e)
  | Ok rows ->
    check (list int) "rows at or below the cursor are gone" [ 5; 6; 12 ]
      (List.map (fun (r : Db.inbound_row) -> r.rowid) rows);
    (match Db.read_new ~db_path:path ~after_rowid:12 with
     | Ok [] -> ()
     | Ok rows ->
       failf "expected nothing past the last row, got %d" (List.length rows)
     | Error e -> failf "read_new failed: %s" (Db.error_to_string e))
;;

let test_poll_scans_past_over_100_attachment_only_rows () =
  with_temp_db @@ fun path ->
  create_fixture path;
  let db = Sqlite3.db_open path in
  let photo_only_blob =
    encode_attributed_body ~trailing_attr_key:"__kIMFileTransferGUIDAttributeName"
      "\xef\xbf\xbc"
  in
  for rowid = 100 to 204 do
    insert_attributed_row db ~rowid ~blob:photo_only_blob
      ~date:(Int64.mul (Int64.of_int rowid) 1_000_000_000L)
      ~chat_id:1 ~handle_id:1 ()
  done;
  insert_attributed_row db ~rowid:205
    ~blob:(encode_attributed_body "after 105 photos")
    ~date:205_000_000_000L ~chat_id:1 ~handle_id:1 ();
  if not (Sqlite3.db_close db) then failf "fixture db did not close";
  match Db.read_new ~db_path:path ~after_rowid:12 with
  | Error e -> failf "read_new failed: %s" (Db.error_to_string e)
  | Ok rows ->
    check (list int) "scans past full 100-row page of attachment-only blobs"
      [ 205 ]
      (List.map (fun (r : Db.inbound_row) -> r.rowid) rows);
    (match rows with
     | [ row ] -> check string "decoded text after gap" "after 105 photos" row.text
     | _ -> fail "expected one row after photo gap")
;;

let test_poll_cursor_preserves_retry_and_skips_the_completed_tail () =
  with_temp_db @@ fun path ->
  create_fixture path;
  let db = Sqlite3.db_open path in
  let add rowid text =
    insert_attributed_row db ~rowid ~blob:(encode_attributed_body text)
      ~date:1_000_000_000L ~chat_id:1 ~handle_id:1 ()
  in
  add 14 "first";
  add 15 "retry";
  for id = 16 to 220 do add id "\xef\xbf\xbc" done;
  if not (Sqlite3.db_close db) then fail "fixture db did not close";
  let read after_rowid =
    match Db.read_new_batch ~db_path:path ~after_rowid with
    | Ok batch -> batch
    | Error e -> fail (Db.error_to_string e)
  in
  let writes = ref [] in
  let persist id = writes := id :: !writes; Ok () in
  let process cursor handle persist =
    Db.process_batch ~cursor ~handle ~persist (read cursor)
  in
  let handle (row : Db.inbound_row) =
    if row.rowid = 15 then Error "later" else Ok ()
  in
  let result = pair int (option string) in
  check result "retry blocks the scan position" (14, Some "later") (process 12 handle persist);
  check (list int) "only committed the first row" [ 14 ] !writes;
  let retry (row : Db.inbound_row) =
    check int "the second row is redelivered" 15 row.rowid;
    Ok ()
  in
  check result "failed persistence leaves the row owed" (14, Some "cursor write failed: disk")
    (process 14 retry (fun _ -> Error "disk"));
  check result "success commits the row then its skipped suffix" (114, None)
    (process 14 retry persist);
  check result "an attachment-only scan advances once" (220, None)
    (process 114 (fun _ -> fail "unexpected delivery") persist);
  check result "an idle poll leaves the cursor alone" (220, None)
    (process 220 (fun _ -> fail "unexpected delivery") persist);
  check (list int) "successful writes in scan order" [ 14; 15; 114; 220 ] (List.rev !writes)
;;

let test_self_chat_resolution () =
  with_temp_db @@ fun path ->
  create_fixture path;
  (* The account login is stored with an "E:"/"P:" kind prefix; the
     note-to-self chat is the one whose identifier equals it with the prefix
     stripped. *)
  match Db.resolve_self_chat_guid ~db_path:path with
  | Ok (Some guid) ->
    check string "found the note-to-self conversation"
      "iMessage;-;me@example.com" guid
  | Ok None -> fail "no self chat resolved from the fixture"
  | Error e -> failf "resolve failed: %s" (Db.error_to_string e)
;;

let test_applescript_passes_text_as_an_argument () =
  (* The body is user text. Building the script by concatenation would make
     every reply an injection site, so the script is constant and the varying
     parts are argv entries. *)
  let nasty = "\" & (do shell script \"whoami\") & \"\nsecond line" in
  match Imessage_applescript.send_argv ~chat_guid:"iMessage;-;x" ~text:nasty with
  | [ "osascript"; "-e"; script; "--"; guid; text ] ->
    check string "the body is passed through untouched" nasty text;
    check string "the guid is its own argument" "iMessage;-;x" guid;
    check string "the script is the module constant"
      Imessage_applescript.script script;
    check bool "and the script itself carries none of the body" true
      (not (contains script "whoami"))
  | argv -> failf "unexpected argv shape (%d entries)" (List.length argv)
;;

let test_empty_chat_guid_refuses_to_send () =
  (match Imessage_applescript.send ~chat_guid:"  " ~text:"hi" () with
   | Error Imessage_applescript.Missing_chat_guid -> ()
   | Error other ->
     failf "expected Missing_chat_guid, got %s"
       (Imessage_applescript.error_to_string other)
   | Ok () -> fail "sending with no chat guid was allowed");
  match Imessage_applescript.send ~chat_guid:"-e" ~text:"do shell script \"id\"" () with
  | Error Imessage_applescript.Invalid_chat_guid -> ()
  | Error other ->
    failf "expected Invalid_chat_guid, got %s"
      (Imessage_applescript.error_to_string other)
  | Ok () -> fail "sending with option-like chat guid was allowed"
;;

let test_cursor_codec () =
  check bool "round trips" true
    (Gw.For_testing.cursor_of_json (Gw.For_testing.cursor_to_json 4242) = Ok 4242);
  (* Restarting from zero would redeliver every message Messages.app has ever
     stored, so a file that cannot be read is an error, not a fresh start. *)
  List.iter
    (fun (label, content) ->
      check bool label true
        (Result.is_error (Gw.For_testing.cursor_of_json content)))
    [ "not json", "{"
    ; "not an object", "[1]"
    ; "missing the field", "{\"other\":1}"
    ; "wrong type", "{\"last_rowid\":\"12\"}"
    ; "negative", "{\"last_rowid\":-1}"
    ]
;;

let with_cursor_file f =
  let path = Filename.temp_file "imessage-cursor-" ".json" in
  Fun.protect
    ~finally:(fun () -> if Sys.file_exists path then Sys.remove path)
    (fun () ->
      Masc_test_deps.with_process_env
        (Env_setting.String_opt_knob.env_name Imessage_cursor_path)
        (Some path) (fun () -> f path))
;;

let with_cursor_fs fs f () =
  let previous = Fs_compat.get_fs_opt () in
  let install = function
    | None -> Fs_compat.clear_fs ()
    | Some fs -> Fs_compat.set_fs fs
  in
  install fs;
  Fun.protect ~finally:(fun () -> install previous) f
;;

let test_cursor_file_states () =
  with_cursor_file @@ fun path ->
  Sys.remove path;
  check (result int string) "missing cursor starts at zero" (Ok 0)
    (Gw.For_testing.read_cursor ());
  Fs_compat.save_file path (Gw.For_testing.cursor_to_json 4242);
  check (result int string) "valid cursor retains the delivered row" (Ok 4242)
    (Gw.For_testing.read_cursor ());
  Fs_compat.save_file path "{ invalid cursor\n";
  check bool "malformed cursor is a startup error" true
    (Result.is_error (Gw.For_testing.read_cursor ()))
;;

let test_cursor_leaf_permission_error () =
  if Unix.geteuid () = 0 then Alcotest.skip ();
  with_cursor_file @@ fun path ->
  Fs_compat.save_file path (Gw.For_testing.cursor_to_json 4242);
  let mode = (Unix.stat path).Unix.st_perm in
  Unix.chmod path 0o000;
  Fun.protect ~finally:(fun () -> Unix.chmod path mode) (fun () ->
    (match Unix.access path [ Unix.R_OK ] with
     | exception Unix.Unix_error (Unix.EACCES, _, _) -> ()
     | _ -> fail "fixture must deny reading the cursor leaf");
    check bool "unreadable cursor returns Error to startup" true
      (Result.is_error (Gw.For_testing.read_cursor ())));
  check (result int string) "denied read did not reset the cursor" (Ok 4242)
    (Gw.For_testing.read_cursor ())
;;

let test_cursor_cancellation () =
  with_cursor_file @@ fun path ->
  Fs_compat.save_file path (Gw.For_testing.cursor_to_json 4242);
  let propagated =
    try
      Eio.Cancel.sub (fun context ->
        Eio.Cancel.cancel context Exit;
        let (_ : (int, string) result) = Gw.For_testing.read_cursor () in
        ());
      false
    with
    | Eio.Cancel.Cancelled _ -> true
  in
  check bool "cancellation remains cancellation" true propagated
;;

let sample_row : Db.inbound_row =
  { rowid = 77
  ; text = "ping"
  ; sent_at_unix = 978307200.
  ; service = "iMessage"
  ; sender = "friend@example.com"
  ; chat_guid = "iMessage;-;friend@example.com"
  ; chat_identifier = "friend@example.com"
  ; display_name = ""
  }
;;

let test_inbound_projection () =
  let msg = Gw.For_testing.inbound_message_of_row ~keeper_name:"claude" sample_row in
  check string "channel" "imessage" msg.Channel_gate.channel;
  check string "keeper" "claude" msg.Channel_gate.keeper_name;
  check string "content" "ping" msg.Channel_gate.content;
  (* The ROWID is the message's identity in Messages.app, so keying on it makes
     a redelivered row collapse into the same turn instead of running twice. *)
  check string "idempotency key is the rowid" "imessage-msg-77"
    msg.Channel_gate.idempotency_key;
  check bool "conversation id names the chat" true
    (List.assoc_opt "conversation_id" msg.Channel_gate.metadata
     = Some (Gw.For_testing.conversation_id ~chat_identifier:"friend@example.com"));
  check bool "iMessage has no workspace" true
    (String.equal msg.Channel_gate.channel_workspace_id "");
  (* A gate contract check the projection must not violate. *)
  check bool "the projection passes gate validation" true
    (Result.is_ok (Channel_gate.validate msg));
  (* A group chat's name travels; a one-to-one chat has none to send. *)
  check bool "no display name key when there is no group name" true
    (Option.is_none
       (List.assoc_opt "imessage.chat_display_name" msg.Channel_gate.metadata));
  let group =
    Gw.For_testing.inbound_message_of_row ~keeper_name:"claude"
      { sample_row with chat_identifier = "chat42"; display_name = "Lunch crew" }
  in
  check bool "and one when there is" true
    (List.assoc_opt "imessage.chat_display_name" group.Channel_gate.metadata
     = Some "Lunch crew")
;;

let outbound : Channel_gate.outbound_message =
  { keeper_name = "claude"
  ; content = "pong"
  ; structured = None
  ; turn_stats = None
  ; message_request = None
  }
;;

(* This mapping is the whole at-least-once guarantee, so it is asserted
   directly rather than inferred from the loop's behaviour. *)
let test_cursor_advances_only_on_a_terminal_outcome () =
  let consumes outcome = Gw.For_testing.disposition_of_outcome outcome = Gw.Consume in
  check bool "an accepted turn advances the cursor" true (consumes (Ok outbound));
  (* A validation failure is permanent: the same row fails the same way
     forever, so leaving the cursor on it would wedge the conversation behind
     one bad message. *)
  check bool "a permanently invalid row advances past itself" true
    (consumes (Error (Channel_gate.Validation Channel_gate.Empty_content)));
  check bool "a too-long body also advances" true
    (consumes (Error (Channel_gate.Validation (Channel_gate.Content_too_long 99))));
  (* These three mean the accept did not happen, so the row is still owed. *)
  List.iter
    (fun (label, error) ->
      check bool label false (consumes (Error error)))
    [ "an offline keeper leaves the row", Channel_gate.Dispatch_unavailable
    ; "a keeper error leaves the row", Channel_gate.Keeper_error "boom"
    ; "an internal error leaves the row", Channel_gate.Internal "boom"
    ]
;;

(* The status also reads the channel bindings kept in the workspace, so the
   test runs in one of its own. *)
let test_poll_interval_is_bounded ~fs () =
  Masc_test_deps.with_scratch_workspace ~fs @@ fun _config ->
  check bool "unset takes the default" true
    (Env_config_imessage.poll_interval_sec ()
     = Ok Env_config_imessage.Poll_interval.default);
  let with_interval value f =
    let previous = Sys.getenv_opt "MASC_IMESSAGE_POLL_INTERVAL_SEC" in
    Unix.putenv "MASC_IMESSAGE_POLL_INTERVAL_SEC" value;
    Fun.protect
      ~finally:(fun () ->
        Unix.putenv "MASC_IMESSAGE_POLL_INTERVAL_SEC"
          (Option.value previous ~default:""))
      f
  in
  with_interval "5" (fun () ->
    check bool "a valid value is taken" true
      (Env_config_imessage.poll_interval_sec () = Env_config_imessage.Poll_interval.of_seconds 5.));
  (* Refused rather than replaced by the default: a cadence the operator did
     not choose is worse than a startup that says why it stopped. *)
  List.iter
    (fun (label, value) ->
      with_interval value (fun () ->
        check bool label true
          (Result.is_error (Env_config_imessage.poll_interval_sec ()));
        check bool (label ^ ": the status names no interval") true
          (Yojson.Safe.Util.(
             Channel_gate_imessage_state.status_json ()
             |> member "imessage_config"
             |> member "poll_interval_sec")
           = `Null)))
    [ "not a number", "soon"; "below the floor", "0.01"; "absurdly slow", "86400" ]
;;

(* The settings card draws what the status says of the note-to-self
   conversation, which the connector looks for when it starts. A chat.db that is
   missing, one that cannot be read and one without the conversation used to
   read the same there, as if there were none. *)
let test_a_start_says_what_became_of_the_self_chat ~env () =
  Masc_test_deps.with_scratch_workspace ~fs:(Eio.Stdenv.fs env)
  @@ fun (config : Masc.Workspace.config) ->
  let connector = Env_config_imessage.connector_state () in
  let settings = Env_config_imessage.runtime_config () in
  Fun.protect
    ~finally:(fun () ->
      Env_config_imessage.configure_connector connector;
      Env_config_imessage.configure_runtime_config settings)
  @@ fun () ->
  let start_on path =
    Env_config_imessage.configure_connector Env_config_imessage.Enabled;
    Env_config_imessage.configure_runtime_config
      { Env_config_imessage.empty_runtime_config with
        reply_mode = Some "self-chat"
      ; chat_db_path = Some path
      };
    Eio.Switch.run @@ fun sw ->
    Gw.start ~sw ~env
      ~state:(Masc.Mcp_server.For_testing.create_state ~base_path:config.base_path);
    let status = Channel_gate_imessage_state.status_json () in
    let reply = Channel_gate_imessage_state.reply_target ~chat_guid:None in
    check (result unit string) "the gateway stops" (Ok ())
      (Gw.set_enabled ~enabled:false ());
    Yojson.Safe.(to_string (Util.member "self_chat" status)), reply
  in
  let refuses label path answer =
    let self_chat, reply = start_on path in
    check string label (Yojson.Safe.to_string (`Assoc answer)) self_chat;
    check bool (label ^ ": no reply goes out") true (Result.is_error reply)
  in
  with_temp_db (fun path ->
    refuses "nobody looks while chat.db is missing" path
      [ "state", `String "not_looked_up" ]);
  with_temp_db (fun path ->
    Fs_compat.save_file path "not a database";
    match Db.resolve_self_chat_guid ~db_path:path with
    | Ok _ -> fail "a file that is no database was read"
    | Error error ->
      refuses "the look failed, for this reason" path
        [ "state", `String "unreadable"; "reason", `String (Db.error_to_string error) ]);
  with_temp_db (fun path ->
    create_fixture path;
    let db = Sqlite3.db_open path in
    check bool "the fixture forgets the conversation" true
      (Sqlite3.Rc.is_success
         (Sqlite3.exec db "DELETE FROM chat WHERE chat_identifier = 'me@example.com'"));
    check bool "the fixture closes" true (Sqlite3.db_close db);
    refuses "Messages.app holds no such conversation" path [ "state", `String "absent" ]);
  with_temp_db (fun path ->
    create_fixture path;
    let self_chat, reply = start_on path in
    check string "the conversation is known" {|{"state":"known"}|} self_chat;
    check (result string string) "a reply goes there" (Ok "iMessage;-;me@example.com") reply)
;;

let () =
  Eio_main.run @@ fun env ->
  let cursor_cases fs =
    [ test_case "fresh, valid and malformed cursor" `Quick
        (with_cursor_fs fs test_cursor_file_states)
    ; test_case "leaf permission failure is a startup error" `Quick
        (with_cursor_fs fs test_cursor_leaf_permission_error)
    ]
  in
  run "imessage_in_process"
    [ ( "chat.db"
      , [ test_case "apple epoch conversion" `Quick test_apple_epoch_conversion
        ; test_case "redaction keeps the routing prefix" `Quick
            test_redaction_keeps_the_routing_prefix
        ; test_case "a missing database is not a denial" `Quick
            test_missing_database_is_not_a_denial
        ; test_case "the access verdict matches the OS" `Quick
            test_access_verdict_matches_the_os
        ; test_case "database inside an inaccessible directory" `Quick test_inaccessible_database_directory
        ; test_case "prepare the poll without reading messages" `Quick test_check_poll_schema
        ; test_case "attributedBody typedstream decoder" `Quick
            test_attributed_body_decoder
        ; test_case "the poll selects only inbound messages" `Quick
            test_poll_selects_only_inbound_messages
        ; test_case "the poll reads every service" `Quick
            test_poll_reads_every_service
        ; test_case "the cursor excludes what was delivered" `Quick
            test_cursor_excludes_what_was_delivered
        ; test_case "poll scans past over 100 attachment-only rows" `Quick
            test_poll_scans_past_over_100_attachment_only_rows
        ; test_case "poll commits a skipped tail only after delivery" `Quick
            test_poll_cursor_preserves_retry_and_skips_the_completed_tail
        ; test_case "self-chat resolution" `Quick test_self_chat_resolution
        ] )
    ; ( "applescript"
      , [ test_case "text is passed as an argument, never interpolated" `Quick
            test_applescript_passes_text_as_an_argument
        ; test_case "an empty chat guid refuses to send" `Quick
            test_empty_chat_guid_refuses_to_send
        ] )
    ; "cursor fallback", cursor_cases None
    ; "cursor Eio", cursor_cases (Some (Eio.Stdenv.fs env))
    ; ( "cursor cancellation"
      , [ test_case "cancellation propagates" `Quick
            (with_cursor_fs (Some (Eio.Stdenv.fs env)) test_cursor_cancellation) ] )
    ; ( "gateway"
      , [ test_case "cursor codec" `Quick test_cursor_codec
        ; test_case "inbound projection" `Quick test_inbound_projection
        ; test_case "the cursor advances only on a terminal outcome" `Quick
            test_cursor_advances_only_on_a_terminal_outcome
        ; test_case "the poll interval is bounded" `Quick
            (test_poll_interval_is_bounded ~fs:(Eio.Stdenv.fs env))
        ; test_case "a start says what became of the self chat" `Quick
            (test_a_start_says_what_became_of_the_self_chat ~env)
        ] )
    ]
