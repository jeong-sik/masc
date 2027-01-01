open Result.Syntax
type speaker = Keeper | Participant
type message = {
  id : int; at : float; who : string; speaker : speaker;
  machine : Machine_lane.t; text : string;
}
type member = { name : string; speaker : speaker; machine : Machine_lane.t; seen_at : float }
type posting = {
  sender : string;
  client_id : string;
  message_id : string;
  row_id : int;
  on_machine : Machine_lane.t;
  body : string;
}
type snapshot = {
  messages : message list;
  members : member list;
  has_more : bool;
  posting : posting option;
}
type change = {
  machine : Machine_lane.t;
  message_committed : bool;
  membership_changed : bool;
}
type error = Invalid_request of string | Conflict of string | Unavailable of string
type operation = Join | Read of int option | Say of { message_id : string; text : string } | Leave
type action = { client_id : string; machine : Machine_lane.t; operation : operation }
let operation action = action.operation
let history_page_size = 100
let presence_seconds = 60.
let error_message = function Invalid_request s | Conflict s | Unavailable s -> s
let speaker_name = function Keeper -> "keeper" | Participant -> "participant"
let machine_of_string value =
  match Machine_lane.of_wire value with
  | Some machine -> Ok machine
  | None -> Error (Invalid_request "machine must be msx or dos")
let speaker_of_string = function
  | "keeper" -> Ok Keeper | "participant" -> Ok Participant
  | _ -> Error (Unavailable "invalid stored speaker")
let identifier field value =
  if String.length value < 1 || String.length value > 128
     || not (String.for_all (function 'a'..'z' | 'A'..'Z' | '0'..'9' | '-' | '_' | '.' -> true | _ -> false) value)
  then Error (Invalid_request (field ^ " must be 1..128 ASCII letters, digits, dots, underscores or hyphens"))
  else Ok value

(* Unicode White_Space property. [String.trim] removes only ASCII spaces, so
   a no-break or ideographic space alone would otherwise count as text. *)
let is_white_space uchar = match Uchar.to_int uchar with
  | 0x09 | 0x0A | 0x0B | 0x0C | 0x0D | 0x20 | 0x85 | 0xA0 | 0x1680
  | 0x2028 | 0x2029 | 0x202F | 0x205F | 0x3000 -> true
  | code -> code >= 0x2000 && code <= 0x200A

(* Callers check [String.is_valid_utf_8] first; an invalid byte still counts
   as content so the validity check reports it. *)
let has_non_space text =
  let rec scan index =
    index < String.length text
    && (let decoded = String.get_utf_8_uchar text index in
        (not (Uchar.utf_decode_is_valid decoded))
        || (not (is_white_space (Uchar.utf_decode_uchar decoded)))
        || scan (index + Uchar.utf_decode_length decoded)) in
  scan 0

let parse_action = function
  | `Assoc fields ->
    let get key = match List.assoc_opt key fields with
      | Some (`String value) -> Ok value
      | Some _ | None -> Error (Invalid_request (key ^ " must be a string")) in
    let* name = get "action" in
    let closed ?optional required =
      Json_decode_fields.object_members ~context:"room request"
        ~required:("action" :: "client_id" :: "machine" :: required) ?optional fields
      |> Result.map_error (fun detail -> Invalid_request detail) in
    let* client_id = get "client_id" in
    let* client_id = identifier "client_id" client_id in
    let* machine = get "machine" in
    let* machine = machine_of_string machine in
    let* operation = match name with
      | "join" -> let+ () = closed [] in Join
      | "leave" -> let+ () = closed [] in Leave
      | "read" ->
        let* () = closed ~optional:["before"] [] in
        (match List.assoc_opt "before" fields with
         | None -> Ok (Read None)
         | Some (`Int n) when n > 0 -> Ok (Read (Some n))
         | Some _ -> Error (Invalid_request "before must be a positive message id"))
      | "say" ->
        let* () = closed ["message_id"; "text"] in
        let* message_id = get "message_id" in
        let* message_id = identifier "message_id" message_id in
        let* text = get "text" in
        if not (has_non_space text) || String.length text > 4096 || not (String.is_valid_utf_8 text)
        then Error (Invalid_request "text must be 1..4096 UTF-8 bytes and contain a non-space character")
        else Ok (Say {message_id; text})
      | _ -> Error (Invalid_request "action must be join, read, say or leave") in
    Ok { client_id; machine; operation }
  | _ -> Error (Invalid_request "room request must be an object")

type presence_operation = Join | Leave

let presence action = match action.operation with
  | Join -> Some (Join, action.client_id)
  | Leave -> Some (Leave, action.client_id)
  | Read _ | Say _ -> None

module Sql = Sqlite_statement.Make (struct
    type t = error

    let sqlite ~operation ~detail =
      Unavailable (Printf.sprintf "game room storage: %s: %s" operation detail)
  end)

let schema = {|
CREATE TABLE IF NOT EXISTS messages (
 id INTEGER PRIMARY KEY AUTOINCREMENT, at REAL NOT NULL, who TEXT NOT NULL,
 speaker TEXT NOT NULL, machine TEXT NOT NULL, text TEXT NOT NULL,
 client_id TEXT NOT NULL, message_id TEXT NOT NULL,
 UNIQUE(who, client_id, message_id));
CREATE TABLE IF NOT EXISTS members (
 who TEXT NOT NULL, client_id TEXT NOT NULL, speaker TEXT NOT NULL,
 machine TEXT NOT NULL, seen_at REAL NOT NULL, PRIMARY KEY(who, client_id));
CREATE TABLE IF NOT EXISTS presence_observation (
 id INTEGER PRIMARY KEY CHECK(id=1), observed_at REAL NOT NULL);
|}
let dirname = Masc_entry.(name Play)

let with_db ~base_path fn =
  let work () =
    try
      let directory = Filename.concat (Common.masc_dir_from_base_path ~base_path) dirname in
      Fs_compat.mkdir_p directory;
      let db = Sqlite3.db_open (Filename.concat directory "room.sqlite3") in
      Fun.protect ~finally:(fun () ->
        ignore (Sqlite3.db_close db : bool); ignore (Sys.opaque_identity db)) (fun () ->
        let* () =
          Sqlite_file.configure_lock_wait db
          |> Result.map_error (fun detail -> Unavailable detail) in
        let* () =
          Sqlite_file.set_journal db Wal
          |> Result.map_error (fun error ->
            Unavailable (Sqlite_file.journal_error_to_string error)) in
        let* () = Sql.exec db ~operation:"create the room tables" ("PRAGMA synchronous=FULL;" ^ schema) in
        fn db)
    with
    | Sqlite3.Error message | Sys_error message -> Error (Unavailable message)
    | Unix.Unix_error (error, operation, _) -> Error (Unavailable (operation ^ ": " ^ Unix.error_message error))
  in
  match Fs_compat.execution_context () with
  | Non_eio -> work ()
  | Eio_fiber -> Systhread_host.run ~label:"public game room" work

let text value = Sqlite3.Data.TEXT value
let stored_machine stmt index =
  machine_of_string (Sqlite3.column_text stmt index)
  |> Result.map_error (fun error -> Unavailable (error_message error))
let snapshot db ~now ~before =
  let* messages = Sql.rows db ~operation:"read messages"
      "SELECT id,at,who,speaker,machine,text FROM messages WHERE (? IS NULL OR id < ?) ORDER BY id DESC LIMIT ?"
      [ (match before with None -> Sqlite3.Data.NULL | Some n -> INT (Int64.of_int n));
        (match before with None -> Sqlite3.Data.NULL | Some n -> INT (Int64.of_int n));
        INT (Int64.of_int (history_page_size + 1)) ]
      (fun stmt ->
        let* speaker = speaker_of_string (Sqlite3.column_text stmt 3) in
        let* machine = stored_machine stmt 4 in
        Ok { id = Sqlite3.column_int stmt 0; at = Sqlite3.column_double stmt 1;
             who = Sqlite3.column_text stmt 2; speaker; machine; text = Sqlite3.column_text stmt 5 }) in
  let* members = Sql.rows db ~operation:"read members"
      "SELECT who,speaker,machine,MAX(seen_at) FROM members WHERE seen_at > ? GROUP BY who ORDER BY who"
      [FLOAT (now -. presence_seconds)] (fun stmt ->
        let* speaker = speaker_of_string (Sqlite3.column_text stmt 1) in
        let* machine = stored_machine stmt 2 in
        Ok {name = Sqlite3.column_text stmt 0; speaker; machine; seen_at = Sqlite3.column_double stmt 3}) in
  Ok { messages = List.rev (List.take history_page_size messages); members;
       has_more = List.length messages > history_page_size; posting = None }

let public_membership snapshot =
  snapshot.members
  |> List.map (fun (member : member) -> member.name, member.speaker, member.machine)
  |> List.sort_uniq compare

let previous_observation db ~now =
  let+ previous = Sql.first db ~operation:"read the last look at the room"
      "SELECT observed_at FROM presence_observation WHERE id=1" []
      (fun stmt -> Ok (Sqlite3.column_double stmt 0)) in
  Option.value previous ~default:now

let perform_with_change ~base_path ~who ~speaker ~now action = with_db ~base_path (fun db ->
  Sql.transaction db Write (fun () ->
    let* previous = previous_observation db ~now in
    let* before = snapshot db ~now:previous ~before:None in
    let* message_committed, posting = match action.operation with
      | Say {message_id; text = body} ->
        let accepted ~inserted row_id =
          let posting = { sender = who; client_id = action.client_id; message_id; row_id;
                          on_machine = action.machine; body } in
          Ok (inserted, Some posting)
        in
        let* existing = Sql.rows db ~operation:"look for the message"
            "SELECT id,machine,text FROM messages WHERE who=? AND client_id=? AND message_id=?"
            [text who; text action.client_id; text message_id]
            (fun stmt -> Ok (Sqlite3.column_int stmt 0, Sqlite3.column_text stmt 1, Sqlite3.column_text stmt 2)) in
        (match existing with
         | [] ->
             let* () = Sql.run db ~operation:"keep the message"
                 "INSERT INTO messages(at,who,speaker,machine,text,client_id,message_id) VALUES (?,?,?,?,?,?,?)"
                 [FLOAT now; text who; text (speaker_name speaker); text (Machine_lane.to_wire action.machine);
                  text body; text action.client_id; text message_id] in
             accepted ~inserted:true (Int64.to_int (Sqlite3.last_insert_rowid db))
         | [(row_id, machine, previous)] when machine = Machine_lane.to_wire action.machine && previous = body ->
             accepted ~inserted:false row_id
         | _ -> Error (Conflict "message_id already names a different message; keep the original id only for an identical retry"))
      | Join | Read _ | Leave -> Ok (false, None) in
    let* () = match action.operation with
      | Leave -> Sql.run db ~operation:"leave" "DELETE FROM members WHERE who=? AND client_id=?" [text who; text action.client_id]
      | Join -> Sql.run db ~operation:"join"
          "INSERT INTO members(who,client_id,speaker,machine,seen_at) VALUES (?,?,?,?,?) ON CONFLICT(who,client_id) DO UPDATE SET speaker=excluded.speaker,machine=excluded.machine,seen_at=excluded.seen_at"
          [text who; text action.client_id; text (speaker_name speaker); text (Machine_lane.to_wire action.machine); FLOAT now]
      | Read _ | Say _ -> Ok () in
    let* () = Sql.run db ~operation:"drop who left" "DELETE FROM members WHERE seen_at <= ?" [FLOAT (now -. presence_seconds)] in
    let* after = snapshot db ~now ~before:(match action.operation with Read before -> before | Join | Say _ | Leave -> None) in
    let* () = Sql.run db ~operation:"keep this look"
        "INSERT INTO presence_observation(id,observed_at) VALUES(1,?) ON CONFLICT(id) DO UPDATE SET observed_at=excluded.observed_at"
        [FLOAT now] in
    let change =
      { machine = action.machine
      ; message_committed
      ; membership_changed = public_membership before <> public_membership after
      }
    in
    Ok ({ after with posting }, change)))

let perform ~base_path ~who ~speaker ~now action =
  perform_with_change ~base_path ~who ~speaker ~now action |> Result.map fst

let read ~base_path ~now ~before =
  match before with
  | Some n when n <= 0 -> Error (Invalid_request "before must be a positive message id")
  | None | Some _ -> with_db ~base_path (fun db -> snapshot db ~now ~before)

let snapshot_json ?viewer snapshot =
  let posted = match viewer, snapshot.posting with
    | Some name, Some sent when String.equal sent.sender name ->
      [ "posted", `Assoc
          [ "client_id", `String sent.client_id
          ; "message_id", `String sent.message_id
          ; "who", `String sent.sender
          ; "row_id", `Int sent.row_id
          ; "machine", `String (Machine_lane.to_wire sent.on_machine)
          ; "text", `String sent.body
          ] ]
    | (None | Some _), (None | Some _) -> []
  in
  `Assoc (posted @ (match viewer with
  | None -> [] | Some name -> ["viewer", `String name]) @ [
  "messages", `List (List.map (fun (m : message) -> `Assoc [
    "id", `Int m.id; "at", `Float m.at; "who", `String m.who;
    "speaker", `String (speaker_name m.speaker); "machine", `String (Machine_lane.to_wire m.machine);
    "text", `String m.text]) snapshot.messages);
  "members", `List (List.map (fun (m : member) -> `Assoc [
    "name", `String m.name; "speaker", `String (speaker_name m.speaker);
    "machine", `String (Machine_lane.to_wire m.machine); "seen_at", `Float m.seen_at]) snapshot.members);
  "has_more", `Bool snapshot.has_more;
  "presence_seconds", `Float presence_seconds;
])
