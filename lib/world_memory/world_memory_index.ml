open Result.Syntax
open World_memory_types
module Sql = World_memory_db.Sql

type input =
  { entry_id : string
  ; kind : index_entry_kind
  ; title : string
  ; uri : string
  ; summary : string
  ; facets : string list
  ; sha256 : string option
  }

let each write items =
  List.fold_left
    (fun written item ->
       let* () = written in
       write item)
    (Ok ()) items
;;

let write_entry db (entry : index_entry) =
  let* () =
    Sql.run db ~operation:"write an index entry"
      "INSERT OR REPLACE INTO world_index(entry_id, kind, title, uri, summary, facets_json, \
       sha256, updated_seq) VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)"
      Sqlite3.Data.
        [ TEXT entry.entry_id
        ; TEXT (index_entry_kind_to_string entry.kind)
        ; TEXT entry.title
        ; TEXT entry.uri
        ; TEXT entry.summary
        ; TEXT (World_memory_rows.facets_to_text entry.facets)
        ; opt_text entry.sha256
        ; World_memory_db.int entry.updated_seq
        ]
  in
  World_memory_search.replace db ~kind:(Fts_indexed entry.kind) ~target_id:entry.entry_id
    ~title:entry.title
    ~body:(entry.summary ^ " " ^ entry.uri)
    ~facets:entry.facets
;;

let remove_entry db (entry : index_entry) =
  let* () =
    Sql.run db ~operation:"remove an index entry" "DELETE FROM world_index WHERE entry_id = ?1"
      [ Sqlite3.Data.TEXT entry.entry_id ]
  in
  World_memory_search.remove db ~kind:(Fts_indexed entry.kind) ~target_id:entry.entry_id
;;

let entry_of_input ({ entry_id; kind; title; uri; summary; facets; sha256 } : input) ~seq =
  { entry_id
  ; kind
  ; title
  ; uri
  ; summary
  ; facets = List.sort_uniq String.compare facets
  ; sha256
  ; updated_seq = seq
  }
;;

let sync_on db ~now ~actor ~unread (inputs : input list) =
  let* stored = World_memory_rows.index db in
  let by_id =
    List.fold_left
      (fun by_id (entry : index_entry) -> Set_util.StringMap.add entry.entry_id entry by_id)
      Set_util.StringMap.empty stored
  in
  let changed =
    List.filter
      (fun (input : input) ->
         match Set_util.StringMap.find_opt input.entry_id by_id with
         | None -> true
         | Some entry -> entry <> entry_of_input input ~seq:entry.updated_seq)
      inputs
  in
  let named =
    Set_util.StringSet.of_list
      (unread @ List.map (fun (input : input) -> input.entry_id) inputs)
  in
  let stale =
    List.filter
      (fun (entry : index_entry) -> not (Set_util.StringSet.mem entry.entry_id named))
      stored
  in
  let written = List.length changed and removed = List.length stale in
  let* () =
    if written + removed = 0
    then Ok ()
    else
      let* seq = World_memory_db.next_seq db in
      let* () = each (fun input -> write_entry db (entry_of_input input ~seq)) changed in
      let* () = each (remove_entry db) stale in
      World_memory_change_log.append db ~seq ~kind:Index_upserted ~evidence:None
        ~target_id:"world_index_batch"
        ~summary:
          (Printf.sprintf "index batch reconciled: upserted=%d pruned=%d total=%d" written removed
             (List.length inputs))
        ~actor ~now
  in
  let+ digest, digest_changed = World_memory_digest.commit_on db ~now ~actor in
  written, removed, digest, digest_changed
;;

let sync ~base_path ~now ~actor ~unread inputs =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    World_memory_db.write ~base_path ~now ~actor (fun db ->
      sync_on db ~now ~actor ~unread inputs))
;;

let put ~base_path ~now ~actor input =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    World_memory_db.write ~base_path ~now ~actor (fun db ->
      let* seq = World_memory_db.next_seq db in
      let entry = entry_of_input input ~seq in
      let* () = write_entry db entry in
      let+ () =
        World_memory_change_log.append db ~seq ~kind:Index_upserted ~evidence:None
          ~target_id:entry.entry_id
          ~summary:
            (Printf.sprintf "[%s] %s (%s)" (index_entry_kind_to_string entry.kind) entry.title
               entry.uri)
          ~actor ~now
      in
      entry))
;;
