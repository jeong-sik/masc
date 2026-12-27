open Result.Syntax
open World_memory_types
module Sql = World_memory_db.Sql

let max_rows = 2_000

let append db ~seq ~kind ~evidence ~target_id ~summary ~actor ~now =
  let int = World_memory_db.int in
  let summary =
    String_util.utf8_safe ~max_bytes:max_change_log_summary_bytes ~suffix:"..." summary
    |> String_util.to_string
  in
  let* () =
    Sql.run db ~operation:"write a change"
      "INSERT INTO world_change_log(seq, kind, target_id, summary, actor, recorded_at) \
       VALUES (?1, ?2, ?3, ?4, ?5, ?6)"
      Sqlite3.Data.
        [ int seq
        ; TEXT (change_event_kind_to_string kind)
        ; TEXT target_id
        ; TEXT summary
        ; TEXT actor
        ; FLOAT now
        ]
  in
  let* () =
    match evidence with
    | None -> Ok ()
    | Some evidence ->
      Sql.run db ~operation:"write the evidence of a change"
        "INSERT INTO world_change_evidence(seq, evidence) VALUES (?1, ?2)"
        [ int seq
        ; Sqlite3.Data.TEXT (Yojson.Safe.to_string (change_evidence_to_json evidence))
        ]
  in
  Sql.run db ~operation:"remove old changes" "DELETE FROM world_change_log WHERE seq <= ?1"
    [ int (seq - max_rows) ]
;;

let evidence_of_text = function
  | None -> Ok None
  | Some text ->
    (match Yojson.Safe.from_string text with
     | exception Yojson.Json_error detail -> Error (World_memory_db.Invalid_state detail)
     | json ->
       change_evidence_of_json json |> World_memory_db.invalid |> Result.map Option.some)
;;

let read db =
  Sql.rows db ~operation:"read the change log"
    "SELECT l.seq, l.kind, l.target_id, l.summary, l.actor, l.recorded_at, e.evidence \
     FROM world_change_log l LEFT JOIN world_change_evidence e ON e.seq = l.seq \
     ORDER BY l.seq"
    []
    (fun stmt ->
       let text = Sqlite3.column_text stmt in
       let* kind =
         text 1 |> World_memory_rows.known ~what:"change event kind" change_event_kind_of_string
       in
       let* evidence = World_memory_rows.optional_text ~what:"change evidence" stmt 6 in
       let+ evidence = evidence_of_text evidence in
       { seq = Sqlite3.column_int stmt 0
       ; kind
       ; target_id = text 2
       ; summary = text 3
       ; actor = text 4
       ; recorded_at = Sqlite3.column_double stmt 5
       ; evidence
       })
;;

let head events = List.fold_left (fun seq (event : change_event) -> max seq event.seq) 0 events
