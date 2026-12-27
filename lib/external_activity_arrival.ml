type t = {
  count : int;
  last_at : float;
  occurrence : (string * Yojson.Safe.t) list;
}

let count_table =
  "SELECT count(*) FROM sqlite_master WHERE type='table' AND name='webhook_arrivals'"

let ddl = {|
  CREATE TABLE IF NOT EXISTS webhook_arrivals (
    event_key TEXT PRIMARY KEY REFERENCES activity(event_key) ON DELETE CASCADE,
    count INTEGER NOT NULL CHECK (count>=1), last_at REAL NOT NULL, occurrence TEXT NOT NULL
  ) STRICT, WITHOUT ROWID;
|}

let record = {|
  INSERT INTO webhook_arrivals(event_key,count,last_at,occurrence) VALUES (?,?,?,?)
  ON CONFLICT(event_key) DO UPDATE SET count=excluded.count, last_at=excluded.last_at
  WHERE excluded.count>webhook_arrivals.count
|}

let bindings ~event_key { count; last_at; occurrence } =
  [ Sqlite3.Data.TEXT event_key; Sqlite3.Data.INT (Int64.of_int count);
    Sqlite3.Data.FLOAT last_at;
    Sqlite3.Data.TEXT (Yojson.Safe.to_string (`Assoc occurrence)) ]

let columns ~present =
  if present then
    List.map (fun column ->
      ",(SELECT " ^ column ^ " FROM webhook_arrivals w WHERE w.event_key=activity.event_key)")
      [ "count"; "last_at"; "occurrence" ]
    |> String.concat ""
  else ",NULL,NULL,NULL"

let of_row st first =
  match Sqlite3.column st first, Sqlite3.column st (first + 1), Sqlite3.column st (first + 2) with
  | Sqlite3.Data.NULL, Sqlite3.Data.NULL, Sqlite3.Data.NULL -> Ok None
  | INT count, FLOAT last_at, TEXT occurrence ->
      (match Yojson.Safe.from_string occurrence with
       | `Assoc occurrence -> Ok (Some { count = Int64.to_int count; last_at; occurrence })
       | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
           Error "a stored webhook arrival names no event"
       | exception Yojson.Json_error detail -> Error detail)
  | (NONE | NULL | INT _ | FLOAT _ | TEXT _ | BLOB _), _, _ ->
      Error "a stored webhook arrival has an unknown shape"

let to_json ~first_at { count; last_at; occurrence } =
  `Assoc (["count", `Int count; "first_at", `Float first_at; "last_at", `Float last_at] @ occurrence)
