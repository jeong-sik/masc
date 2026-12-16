type t =
  | Attention of { event_id : string }
  | Reply_span of { operation_id : string; first_seq : int; last_seq : int }
  | Tool_call of { execution_id : string }

let valid = function
  | Attention { event_id } -> event_id <> ""
  | Reply_span { operation_id; first_seq; last_seq } ->
      operation_id <> "" && 0 <= first_seq && first_seq <= last_seq
  | Tool_call { execution_id } -> execution_id <> ""

(* SQLite passes a CHECK that evaluates to NULL, so every column a kind
   needs is tested with IS NOT NULL before its value. *)
let ddl = {|
  CREATE TABLE IF NOT EXISTS chat_sources (
    activity_id TEXT PRIMARY KEY REFERENCES activity(id) ON DELETE CASCADE,
    kind TEXT NOT NULL,
    event_id TEXT, operation_id TEXT, first_seq INTEGER, last_seq INTEGER, execution_id TEXT,
    CHECK (CASE kind
      WHEN 'attention' THEN event_id IS NOT NULL AND event_id <> ''
        AND operation_id IS NULL AND first_seq IS NULL AND last_seq IS NULL AND execution_id IS NULL
      WHEN 'reply_span' THEN operation_id IS NOT NULL AND operation_id <> ''
        AND first_seq IS NOT NULL AND last_seq IS NOT NULL AND first_seq >= 0 AND last_seq >= first_seq
        AND event_id IS NULL AND execution_id IS NULL
      WHEN 'tool_call' THEN execution_id IS NOT NULL AND execution_id <> ''
        AND event_id IS NULL AND operation_id IS NULL AND first_seq IS NULL AND last_seq IS NULL
      ELSE 0 END)
  ) STRICT;
|}

let insert = {|
  INSERT INTO chat_sources(activity_id,kind,event_id,operation_id,first_seq,last_seq,execution_id)
  SELECT id,?,?,?,?,?,? FROM activity WHERE event_key=?
|}

let text value = Sqlite3.Data.TEXT value
let int value = Sqlite3.Data.INT (Int64.of_int value)
let null = Sqlite3.Data.NULL

let bindings ~event_key source =
  let columns = match source with
    | Attention { event_id } -> [text "attention"; text event_id; null; null; null; null]
    | Reply_span { operation_id; first_seq; last_seq } ->
        [text "reply_span"; null; text operation_id; int first_seq; int last_seq; null]
    | Tool_call { execution_id } -> [text "tool_call"; null; null; null; null; text execution_id] in
  columns @ [text event_key]

let select count =
  "SELECT activity_id,kind,event_id,operation_id,first_seq,last_seq,execution_id FROM chat_sources WHERE activity_id IN ("
  ^ String.concat "," (List.init count (fun _ -> "?")) ^ ")"

let of_row st =
  let text i = match Sqlite3.column st i with
    | Sqlite3.Data.TEXT value -> Some value
    | NONE | NULL | INT _ | FLOAT _ | BLOB _ -> None in
  let int i = match Sqlite3.column st i with
    | Sqlite3.Data.INT value -> Some (Int64.to_int value)
    | NONE | NULL | TEXT _ | FLOAT _ | BLOB _ -> None in
  match text 1, text 2, text 3, int 4, int 5, text 6 with
  | Some "attention", Some event_id, None, None, None, None -> Some (Attention { event_id })
  | Some "reply_span", None, Some operation_id, Some first_seq, Some last_seq, None ->
      Some (Reply_span { operation_id; first_seq; last_seq })
  | Some "tool_call", None, None, None, None, Some execution_id -> Some (Tool_call { execution_id })
  | _ -> None
