open Result.Syntax
open World_memory_types
module Sql = World_memory_db.Sql

type action =
  | Recorded
  | Revised
  | Retracted

type writer = Librarian_promotion of { keeper_id : string }

type event =
  { seq : int
  ; revision : int
  ; claim : string
  ; at_unix : float
  ; lifecycle : lifecycle
  ; action : action
  ; actor : string
  ; writer : writer option
  ; promotion_source_recorded : bool
  }

type t =
  { captured : event
  ; events : event list
  ; complete : bool
  }

type captured =
  { fact_id : string
  ; revision : int
  ; updated_seq : int
  ; claim : string
  }

type promotion =
  { keeper_id : string
  ; receipt : Librarian_lifecycle.world_promotion_receipt option
  }

let action ~previous_scope lifecycle =
  match previous_scope with
  | None -> Recorded
  | Some (_ : scope) -> if is_active_lifecycle lifecycle then Revised else Retracted
;;

let action_to_string = function
  | Recorded -> "recorded"
  | Revised -> "revised"
  | Retracted -> "retracted"
;;

let is_public ~scope ~previous_scope =
  not (is_private_scope scope || Option.exists is_private_scope previous_scope)
;;

let record db ~previous ~(fact : world_fact) ~promotion ~actor ~now =
  let previous_scope = Option.map (fun (previous : world_fact) -> previous.scope) previous in
  if not (is_public ~scope:fact.scope ~previous_scope)
  then Ok ()
  else (
    let int = World_memory_db.int in
    let* () =
      Sql.run db ~operation:"write a fact's version"
        {|INSERT INTO world_fact_history(
            fact_id, seq, revision, claim, scope, previous_scope, lifecycle, action,
            actor, recorded_at, writer_keeper_id
          ) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11)|}
        Sqlite3.Data.
          [ TEXT fact.fact_id
          ; int fact.updated_seq
          ; int fact.revision
          ; TEXT fact.claim
          ; TEXT (scope_to_string fact.scope)
          ; opt_text (Option.map scope_to_string previous_scope)
          ; TEXT (lifecycle_to_string fact.lifecycle)
          ; TEXT (action_to_string (action ~previous_scope fact.lifecycle))
          ; TEXT actor
          ; FLOAT now
          ; opt_text (Option.map (fun promotion -> promotion.keeper_id) promotion)
          ]
    in
    match Option.bind promotion (fun promotion -> promotion.receipt) with
    | None -> Ok ()
    | Some receipt ->
      Sql.run db ~operation:"write a promotion's receipt"
        "INSERT INTO world_fact_promotion_sources(fact_id, seq, receipt) VALUES (?1, ?2, ?3)"
        Sqlite3.Data.
          [ TEXT fact.fact_id
          ; int fact.updated_seq
          ; TEXT
              (Yojson.Safe.to_string
                 (Librarian_lifecycle.world_promotion_receipt_to_json receipt))
          ])
;;

(* A fact can have far more versions than a reply shows. *)
let neighbours = 12

let event_of_row stmt =
  let text = Sqlite3.column_text stmt and int = Sqlite3.column_int stmt in
  let* lifecycle =
    text 4 |> World_memory_rows.known ~what:"fact version lifecycle" lifecycle_of_string
  in
  let* previous_scope = World_memory_rows.optional_text ~what:"previous scope" stmt 3 in
  let* previous_scope =
    match previous_scope with
    | None -> Ok None
    | Some scope ->
      scope_of_stored scope |> World_memory_db.invalid |> Result.map Option.some
  in
  let* writer = World_memory_rows.optional_text ~what:"fact version writer" stmt 8 in
  let action = action ~previous_scope lifecycle in
  let at_unix = Sqlite3.column_double stmt 7 in
  if int 0 <= 0 || int 1 <= 0 || not (Float.is_finite at_unix)
     || not (String.equal (action_to_string action) (text 5))
  then Error (World_memory_db.Invalid_state "invalid fact version")
  else
    Ok
      { seq = int 0
      ; revision = int 1
      ; claim = text 2
      ; at_unix
      ; lifecycle
      ; action
      ; actor = text 6
      ; writer = Option.map (fun keeper_id -> Librarian_promotion { keeper_id }) writer
      ; promotion_source_recorded = int 9 = 1
      }
;;

let events_around db (captured : captured) =
  Sql.rows db ~operation:"read a fact's versions"
    {|WITH
        earlier AS (
          SELECT seq FROM world_fact_history WHERE fact_id = ?1 AND seq < ?2
          ORDER BY seq DESC LIMIT ?3
        ),
        later AS (
          SELECT seq FROM world_fact_history WHERE fact_id = ?1 AND seq > ?2
          ORDER BY seq LIMIT ?3
        ),
        ends AS (
          SELECT MIN(seq) AS seq FROM world_fact_history WHERE fact_id = ?1
          UNION SELECT MAX(seq) FROM world_fact_history WHERE fact_id = ?1
        )
      SELECT h.seq, h.revision, h.claim, h.previous_scope, h.lifecycle, h.action,
             h.actor, h.recorded_at, h.writer_keeper_id,
             EXISTS (SELECT 1 FROM world_fact_promotion_sources s
                     WHERE s.fact_id = h.fact_id AND s.seq = h.seq)
      FROM world_fact_history h
      WHERE h.fact_id = ?1
        AND h.seq IN (SELECT ?2 UNION SELECT seq FROM earlier UNION SELECT seq FROM later
                      UNION SELECT seq FROM ends)
      ORDER BY h.seq|}
    [ Sqlite3.Data.TEXT captured.fact_id
    ; World_memory_db.int captured.updated_seq
    ; World_memory_db.int neighbours
    ]
    event_of_row
;;

let is_captured (captured : captured) (event : event) =
  event.seq = captured.updated_seq
  && event.revision = captured.revision
  && is_active_lifecycle event.lifecycle
  && String.equal event.claim captured.claim
;;

let revisions (events : event list) = List.map (fun (event : event) -> event.revision) events

let on_db db (captured : captured) =
  let* current = World_memory_rows.fact db ~fact_id:captured.fact_id in
  match current with
  | Some current when not (is_private_scope current.scope) ->
    let+ events = events_around db captured in
    List.find_opt (is_captured captured) events
    |> Option.map (fun event ->
      { captured = event
      ; events
      ; complete =
          List.equal Int.equal (revisions events) (List.init current.revision succ)
      })
  | Some _ | None -> Ok None
;;

let read ~base_path captured =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    let+ histories =
      World_memory_db.read ~base_path (fun db ->
        let+ histories =
          List.fold_left
            (fun histories captured ->
               let* histories = histories in
               let+ history = on_db db captured in
               history :: histories)
            (Ok []) captured
        in
        List.rev histories)
    in
    Option.value histories ~default:(List.map (fun _ -> None) captured))
;;

let receipt_of_text text =
  match Yojson.Safe.from_string text with
  | exception Yojson.Json_error detail -> Error (World_memory_db.Invalid_state detail)
  | json ->
    Librarian_lifecycle.world_promotion_receipt_of_json json
    |> Result.map_error (fun error ->
      World_memory_db.Invalid_state (Keeper_memory_os_types.wire_error_to_string error))
;;

let read_promotion_source ~base_path captured ~event_seq ~can_read_source =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    let+ source =
      World_memory_db.read ~base_path (fun db ->
        let* history = on_db db captured in
        match history with
        | None -> Ok None
        | Some (_ : t) ->
          let* promoted =
            Sql.first db ~operation:"read a promotion's receipt"
              {|SELECT h.writer_keeper_id, s.receipt
                FROM world_fact_history h
                JOIN world_fact_promotion_sources s ON s.fact_id = h.fact_id AND s.seq = h.seq
                WHERE h.fact_id = ?1 AND h.seq = ?2 AND h.writer_keeper_id IS NOT NULL|}
              [ Sqlite3.Data.TEXT captured.fact_id; World_memory_db.int event_seq ]
              (fun stmt -> Ok (Sqlite3.column_text stmt 0, Sqlite3.column_text stmt 1))
          in
          (match promoted with
           | Some (keeper_id, receipt) when can_read_source keeper_id ->
             let+ receipt = receipt_of_text receipt in
             Some (keeper_id, receipt)
           | Some _ | None -> Ok None))
    in
    Option.join source)
;;
