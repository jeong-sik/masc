open Result.Syntax
open World_memory_types
module Sql = World_memory_db.Sql

type outcome =
  | Settled
  | Already_ended
  | Not_found

(* The first settlement makes this table. A database that has none holds no
   settled fact. *)
let table = "world_fact_settlements"

let create_table db =
  Sql.exec db ~operation:"create the table of settled facts"
    {|CREATE TABLE IF NOT EXISTS world_fact_settlements (
        fact_id TEXT PRIMARY KEY REFERENCES world_facts(fact_id),
        page TEXT NOT NULL,
        page_revision INTEGER NOT NULL
      ) WITHOUT ROWID;|}
;;

let with_table db ~without read =
  let* exists = Sql.table_exists db table in
  if exists then read () else Ok without
;;

let page_on db ~fact_id =
  with_table db ~without:None (fun () ->
    Sql.first db ~operation:"read the page that settled a fact"
      "SELECT page FROM world_fact_settlements WHERE fact_id = ?1"
      [ Sqlite3.Data.TEXT fact_id ]
      (fun stmt -> Ok (Sqlite3.column_text stmt 0)))
;;

let page_of_text db ~scope ~claim =
  with_table db ~without:None (fun () ->
    Sql.first db ~operation:"read the page that settled a text"
      "SELECT s.page FROM world_fact_settlements s \
       JOIN world_facts f ON f.fact_id = s.fact_id WHERE f.scope = ?1 AND f.claim = ?2"
      Sqlite3.Data.[ TEXT (scope_to_string scope); TEXT claim ]
      (fun stmt -> Ok (Sqlite3.column_text stmt 0)))
;;

let settled_on db =
  with_table db ~without:[] (fun () ->
    let* rows =
      Sql.rows db ~operation:"read the settled facts"
        "SELECT fact_id, page FROM world_fact_settlements ORDER BY fact_id" []
        (fun stmt -> Ok (Sqlite3.column_text stmt 0, Sqlite3.column_text stmt 1))
    in
    let rec with_facts = function
      | [] -> Ok []
      | (fact_id, page) :: rest ->
        let* fact = World_memory_rows.fact db ~fact_id in
        let+ settled = with_facts rest in
        (match fact with
         | Some fact -> (fact, page) :: settled
         | None -> settled)
    in
    with_facts rows)
;;

let settle_on db ~now ~actor ~reads_keeper ~page ~revision fact_id =
  let* stored = World_memory_rows.fact db ~fact_id in
  match stored with
  | Some fact when World_memory_snapshot.shared ~reads_keeper fact ->
    if is_active_lifecycle fact.lifecycle
    then
      let* (_ : world_fact) =
        World_memory_facts.transition_on db ~now ~actor ~fact_id ~to_lifecycle:Superseded
          ~reason:(Printf.sprintf "settled in wiki page %s at revision %d" page revision)
      in
      let* () = create_table db in
      let+ () =
        Sql.run db ~operation:"write the page that settled a fact"
          "INSERT INTO world_fact_settlements(fact_id, page, page_revision) VALUES (?1, ?2, ?3)"
          [ Sqlite3.Data.TEXT fact_id; Sqlite3.Data.TEXT page; World_memory_db.int revision ]
      in
      fact_id, Settled
    else Ok (fact_id, Already_ended)
  | Some _ | None -> Ok (fact_id, Not_found)
;;

let rec each settle = function
  | [] -> Ok []
  | fact_id :: rest ->
    let* outcome = settle fact_id in
    let+ outcomes = each settle rest in
    outcome :: outcomes
;;

let settle ~reads_keeper ~base_path ~now ~actor ~page ~revision fact_ids =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    let reads_keeper = Workspace_memory_visibility.for_projection ~reads_keeper in
    let+ outcomes =
      World_memory_db.update ~base_path ~now ~actor (fun db ->
        let* outcomes = each (settle_on db ~now ~actor ~reads_keeper ~page ~revision) fact_ids in
        if List.exists (fun (_, outcome) -> outcome = Settled) outcomes
        then
          let+ (_ : world_digest * bool) = World_memory_digest.commit_on db ~now ~actor in
          outcomes
        else Ok outcomes)
    in
    match outcomes with
    | Some outcomes -> outcomes
    | None -> List.map (fun fact_id -> fact_id, Not_found) fact_ids)
;;
