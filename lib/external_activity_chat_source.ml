type t =
  | Attention of { event_id : string }
  | Operation_reply of { operation_id : string; turn_ref : string }
  | Posted_message of { message_id : string }

let valid = function
  | Attention { event_id } -> event_id <> ""
  | Operation_reply { operation_id; turn_ref } -> operation_id <> "" && turn_ref <> ""
  | Posted_message { message_id } -> message_id <> ""

(* The first table, [chat_sources], admitted reply and post kinds no writer
   used, and SQLite cannot change its CHECK. Older binaries keep using it. *)
let count_table =
  "SELECT count(*) FROM sqlite_master WHERE type='table' AND name='message_sources'"

(* SQLite passes a CHECK that evaluates to NULL, so every column a kind
   needs is tested with IS NOT NULL before its value. *)
let ddl = {|
  CREATE TABLE IF NOT EXISTS message_sources (
    activity_id TEXT PRIMARY KEY REFERENCES activity(id) ON DELETE CASCADE,
    kind TEXT NOT NULL,
    event_id TEXT, operation_id TEXT, turn_ref TEXT, message_id TEXT,
    CHECK (CASE kind
      WHEN 'attention' THEN event_id IS NOT NULL AND event_id <> ''
        AND operation_id IS NULL AND turn_ref IS NULL AND message_id IS NULL
      WHEN 'reply' THEN operation_id IS NOT NULL AND operation_id <> ''
        AND turn_ref IS NOT NULL AND turn_ref <> ''
        AND event_id IS NULL AND message_id IS NULL
      WHEN 'post' THEN message_id IS NOT NULL AND message_id <> ''
        AND event_id IS NULL AND operation_id IS NULL AND turn_ref IS NULL
      ELSE 0 END)
  ) STRICT;
|}

let insert = {|
  INSERT INTO message_sources(activity_id,kind,event_id,operation_id,turn_ref,message_id)
  SELECT id,?,?,?,?,? FROM activity WHERE event_key=?
|}

let text value = Sqlite3.Data.TEXT value
let null = Sqlite3.Data.NULL

let bindings ~event_key source =
  let columns = match source with
    | Attention { event_id } -> [text "attention"; text event_id; null; null; null]
    | Operation_reply { operation_id; turn_ref } ->
        [text "reply"; null; text operation_id; text turn_ref; null]
    | Posted_message { message_id } -> [text "post"; null; null; null; text message_id] in
  columns @ [text event_key]

let select count =
  "SELECT activity_id,kind,event_id,operation_id,turn_ref,message_id FROM message_sources WHERE activity_id IN ("
  ^ String.concat "," (List.init count (fun _ -> "?")) ^ ")"

let of_row st =
  let text i = match Sqlite3.column st i with
    | Sqlite3.Data.TEXT value -> Some value
    | NONE | NULL | INT _ | FLOAT _ | BLOB _ -> None in
  match text 1, text 2, text 3, text 4, text 5 with
  | Some "attention", Some event_id, None, None, None -> Some (Attention { event_id })
  | Some "reply", None, Some operation_id, Some turn_ref, None ->
      Some (Operation_reply { operation_id; turn_ref })
  | Some "post", None, None, None, Some message_id -> Some (Posted_message { message_id })
  | _ -> None
