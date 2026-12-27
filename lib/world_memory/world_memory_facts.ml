open Result.Syntax
open World_memory_types
module Sql = World_memory_db.Sql

let missing_fact id = Error (World_memory_db.Invalid_state ("world fact not found: " ^ id))

let record db ~kind ~previous ~(fact : world_fact) ~promotion ~summary ~actor ~now =
  let* () = World_memory_fact_history.record db ~previous ~fact ~promotion ~actor ~now in
  World_memory_change_log.append db ~seq:fact.updated_seq ~kind
    ~evidence:
      (Some
         (Fact_written
            { previous = Option.map fact_version previous; current = fact_version fact }))
    ~target_id:fact.fact_id ~summary ~actor ~now
;;

let save db (fact : world_fact) =
  let int = World_memory_db.int in
  Sql.run db ~operation:"write a fact"
    "INSERT INTO world_facts(fact_id, claim, category, facets_json, scope, provenance_json, \
     lifecycle, revision, created_seq, updated_seq) \
     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10) \
     ON CONFLICT(fact_id) DO UPDATE SET claim = excluded.claim, category = excluded.category, \
     facets_json = excluded.facets_json, scope = excluded.scope, \
     provenance_json = excluded.provenance_json, lifecycle = excluded.lifecycle, \
     revision = excluded.revision, updated_seq = excluded.updated_seq"
    Sqlite3.Data.
      [ TEXT fact.fact_id
      ; TEXT fact.claim
      ; TEXT (Keeper_memory_os_types.category_to_string fact.category)
      ; TEXT (World_memory_rows.facets_to_text fact.facets)
      ; TEXT (scope_to_string fact.scope)
      ; TEXT (Yojson.Safe.to_string (provenance_to_json fact.provenance))
      ; TEXT (lifecycle_to_string fact.lifecycle)
      ; int fact.revision
      ; int fact.created_seq
      ; int fact.updated_seq
      ]
;;

(* Only a fact that anybody may read, and that still stands, can be found. *)
let save_search_row db (fact : world_fact) =
  if is_active_lifecycle fact.lifecycle && not (is_private_scope fact.scope)
  then
    World_memory_search.replace db ~kind:Fts_world_fact ~target_id:fact.fact_id
      ~title:
        (scope_to_string fact.scope
         ^ ":"
         ^ Keeper_memory_os_types.category_to_string fact.category)
      ~body:fact.claim ~facets:fact.facets
  else World_memory_search.remove db ~kind:Fts_world_fact ~target_id:fact.fact_id
;;

let says_the_same (stored : world_fact) ~category ~lifecycle (fact : World_memory_write.fact) =
  String.equal stored.claim fact.content.claim
  && stored.category = category
  && List.equal String.equal (List.sort_uniq String.compare stored.facets) fact.content.facets
  && stored.scope = fact.content.scope
  && stored.provenance = fact.provenance
  && stored.lifecycle = lifecycle
;;

let may_become ~fact_id ~lifecycle (stored : world_fact) =
  if not (is_active_lifecycle stored.lifecycle)
  then
    Error
      (Printf.sprintf "cannot mutate terminal world fact %s (%s)" fact_id
         (lifecycle_to_string stored.lifecycle))
  else if stored.lifecycle = lifecycle
  then Ok ()
  else
    transition_lifecycle ~from:stored.lifecycle ~to_:lifecycle
    |> Result.map (fun (_ : lifecycle) -> ())
    |> Result.map_error invalid_lifecycle_transition_to_string
;;

let put_on ?promotion db ~now ~actor ~fact_id ~category ~lifecycle (fact : World_memory_write.fact) =
  let* stored = World_memory_rows.fact db ~fact_id in
  let* () =
    Option.fold stored ~none:(Ok ()) ~some:(may_become ~fact_id ~lifecycle) |> World_memory_db.invalid
  in
  match stored with
  | Some stored when says_the_same stored ~category ~lifecycle fact -> Ok stored
  | Some _ | None ->
    let* seq = World_memory_db.next_seq db in
    let revision, created_seq =
      match stored with
      | None -> 1, seq
      | Some stored -> stored.revision + 1, stored.created_seq
    in
    let { World_memory_write.scope; claim; facets } = fact.content in
    let written =
      { fact_id
      ; claim
      ; category
      ; facets
      ; scope
      ; provenance = fact.provenance
      ; lifecycle
      ; revision
      ; created_seq
      ; updated_seq = seq
      }
    in
    let* () = save db written in
    let* () = save_search_row db written in
    let+ () =
      record db ~kind:Fact_upserted ~previous:stored ~fact:written ~promotion
        ~summary:
          (Printf.sprintf "[%s] rev=%d scope=%s (%dB)" (lifecycle_to_string lifecycle) revision
             (scope_to_string scope) (String.length claim))
        ~actor ~now
    in
    written
;;

let put ~base_path ~now ~actor ~fact_id ~claim ~category ~facets ~scope ~provenance ~lifecycle =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    let* () = World_memory_write.proposers provenance |> World_memory_db.invalid in
    let* fact =
      World_memory_write.fact ~scope ~claim ~facets ~provenance |> World_memory_db.invalid
    in
    World_memory_db.write ~base_path ~now ~actor (fun db ->
      put_on db ~now ~actor ~fact_id ~category ~lifecycle fact))
;;

let transition_on db ~now ~actor ~fact_id ~to_lifecycle ~reason =
  let* stored = World_memory_rows.fact db ~fact_id in
  match stored with
  | None -> missing_fact fact_id
  | Some stored ->
    let* lifecycle =
      transition_lifecycle ~from:stored.lifecycle ~to_:to_lifecycle
      |> Result.map_error invalid_lifecycle_transition_to_string
      |> World_memory_db.invalid
    in
    let* seq = World_memory_db.next_seq db in
    let written =
      { stored with lifecycle; revision = stored.revision + 1; updated_seq = seq }
    in
    let* () = save db written in
    let* () = save_search_row db written in
    let+ () =
      record db ~kind:Fact_lifecycle_changed ~previous:(Some stored) ~fact:written
        ~promotion:None
        ~summary:
          (Printf.sprintf "%s -> %s: %s" (lifecycle_to_string stored.lifecycle)
             (lifecycle_to_string lifecycle) reason)
        ~actor ~now
    in
    written
;;

let transition ~base_path ~now ~actor ~fact_id ~to_lifecycle ~reason =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    let* written =
      World_memory_db.update ~base_path ~now ~actor
        (transition_on ~now ~actor ~fact_id ~to_lifecycle ~reason)
    in
    Option.fold written ~none:(missing_fact fact_id) ~some:Result.ok)
;;

let stored_edge db ~from_fact_id ~to_fact_id ~kind =
  Sql.first db ~operation:"read an edge"
    "SELECT reason, created_seq FROM world_edges \
     WHERE from_fact_id = ?1 AND to_fact_id = ?2 AND kind = ?3"
    Sqlite3.Data.
      [ TEXT from_fact_id; TEXT to_fact_id; TEXT (edge_kind_to_string kind) ]
    (fun stmt ->
       Ok
         { from_fact_id
         ; to_fact_id
         ; kind
         ; reason = Sqlite3.column_text stmt 0
         ; created_seq = Sqlite3.column_int stmt 1
         })
;;

let save_edge db (edge : world_edge) =
  Sql.run db ~operation:"write an edge"
    "INSERT OR REPLACE INTO world_edges(from_fact_id, to_fact_id, kind, reason, created_seq) \
     VALUES (?1, ?2, ?3, ?4, ?5)"
    Sqlite3.Data.
      [ TEXT edge.from_fact_id
      ; TEXT edge.to_fact_id
      ; TEXT (edge_kind_to_string edge.kind)
      ; TEXT edge.reason
      ; World_memory_db.int edge.created_seq
      ]
;;

let add_edge_on db ~now ~actor ~from_fact_id ~to_fact_id ~kind ~reason =
  let scope_of fact_id =
    let* fact = World_memory_rows.fact db ~fact_id in
    Option.fold fact ~none:(missing_fact fact_id) ~some:(fun (fact : world_fact) -> Ok fact.scope)
  in
  let* from_scope = scope_of from_fact_id in
  let* to_scope = scope_of to_fact_id in
  let* stored = stored_edge db ~from_fact_id ~to_fact_id ~kind in
  match stored with
  | Some edge when String.equal edge.reason reason -> Ok edge
  | Some _ | None ->
    let* seq = World_memory_db.next_seq db in
    let edge = { from_fact_id; to_fact_id; kind; reason; created_seq = seq } in
    let* () = save_edge db edge in
    let+ () =
      World_memory_change_log.append db ~seq ~kind:Edge_added
        ~evidence:(Some (Edge_written { from_fact_id; from_scope; to_fact_id; to_scope }))
        ~target_id:from_fact_id
        ~summary:
          (Printf.sprintf "%s --%s--> %s: %s" from_fact_id (edge_kind_to_string kind) to_fact_id
             reason)
        ~actor ~now
    in
    edge
;;

let add_edge ~base_path ~now ~actor ~from_fact_id ~to_fact_id ~kind ~reason =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    let* edge =
      World_memory_db.update ~base_path ~now ~actor
        (add_edge_on ~now ~actor ~from_fact_id ~to_fact_id ~kind ~reason)
    in
    Option.fold edge ~none:(missing_fact from_fact_id) ~some:Result.ok)
;;
