open Result.Syntax
open World_memory_types
open World_memory_db

let known ~what of_string word =
  Option.to_result (of_string word)
    ~none:(Invalid_state (Printf.sprintf "unknown %s: %s" what word))
;;

let optional_text ~what stmt column =
  match Sqlite3.column stmt column with
  | Sqlite3.Data.NULL -> Ok None
  | Sqlite3.Data.TEXT text -> Ok (Some text)
  | Sqlite3.Data.(NONE | INT _ | FLOAT _ | BLOB _) ->
    Error (Invalid_state (what ^ " is not stored as a text"))
;;

let stored_json ~what decode text =
  match Yojson.Safe.from_string text with
  | json -> decode json |> Result.map_error (fun detail -> Invalid_state (what ^ ": " ^ detail))
  | exception Yojson.Json_error detail -> Error (Invalid_state (what ^ ": " ^ detail))
;;

let facets_to_text facets =
  Yojson.Safe.to_string (`List (List.map (fun facet -> `String facet) facets))
;;

let facets_of_text = stored_json ~what:"facets" string_list_of_json

let fact_columns =
  "fact_id, claim, category, facets_json, scope, provenance_json, lifecycle, revision, \
   created_seq, updated_seq"
;;

let fact_of_row stmt =
  let text = Sqlite3.column_text stmt and int = Sqlite3.column_int stmt in
  let* category = text 2 |> known ~what:"category" Keeper_memory_os_types.category_of_string in
  let* facets = facets_of_text (text 3) in
  let* scope = scope_of_stored (text 4) |> invalid in
  let* provenance = text 5 |> stored_json ~what:"provenance" provenance_of_json in
  let+ lifecycle = text 6 |> known ~what:"lifecycle" lifecycle_of_string in
  { fact_id = text 0
  ; claim = text 1
  ; category
  ; facets
  ; scope
  ; provenance
  ; lifecycle
  ; revision = int 7
  ; created_seq = int 8
  ; updated_seq = int 9
  }
;;

let facts ~include_inactive db =
  let only_active =
    if include_inactive
    then ""
    else "WHERE lifecycle IN ('working', 'consolidated', 'canonical')"
  in
  Sql.rows db ~operation:"read the facts"
    (Printf.sprintf "SELECT %s FROM world_facts %s ORDER BY updated_seq DESC, fact_id"
       fact_columns only_active)
    [] fact_of_row
;;

let fact db ~fact_id =
  Sql.first db ~operation:"read a fact"
    (Printf.sprintf "SELECT %s FROM world_facts WHERE fact_id = ?1" fact_columns)
    [ Sqlite3.Data.TEXT fact_id ]
    fact_of_row
;;

let edge_key = "from_fact_id, to_fact_id, kind"
let edge_columns = edge_key ^ ", reason, created_seq"

let edge_of_row ~from_fact_id ~to_fact_id stmt =
  let text = Sqlite3.column_text stmt in
  let+ kind = text 2 |> known ~what:"edge kind" edge_kind_of_string in
  { from_fact_id
  ; to_fact_id
  ; kind
  ; reason = text 3
  ; created_seq = Sqlite3.column_int stmt 4
  }
;;

(* Old writers admitted self-links. A stored self-link is readable by
   preflight but can never be another fact, even when its kind is unknown. *)
let peer_endpoints stmt =
  let from_fact_id = Sqlite3.column_text stmt 0 and to_fact_id = Sqlite3.column_text stmt 1 in
  match check_edge_endpoints ~from_fact_id ~to_fact_id with
  | Ok () -> Some (from_fact_id, to_fact_id)
  | Error _ -> None
;;

let edges ?fact_id db =
  let of_the_fact, values =
    match fact_id with
    | None -> "", []
    | Some id -> "WHERE from_fact_id = ?1 OR to_fact_id = ?1", [ Sqlite3.Data.TEXT id ]
  in
  let+ rows = Sql.fold db ~operation:"read the edges"
    (Printf.sprintf "SELECT %s FROM world_edges %s ORDER BY created_seq, from_fact_id"
       edge_columns of_the_fact)
    values ~init:[] (fun rows stmt ->
      match peer_endpoints stmt with
      | None -> Ok rows
      | Some (from_fact_id, to_fact_id) ->
        (match edge_of_row ~from_fact_id ~to_fact_id stmt with
         | Ok edge -> Ok (edge :: rows)
         | Error (Invalid_state _) -> Error (Invalid_state "unknown World edge kind")
         | Error (Db_unavailable _ as error) -> Error error))
  in
  List.rev rows
;;

module Ids = Set_util.StringSet
type search_links = { opposing : (string * string) list; unverified : Ids.t }
let no_search_links = { opposing = []; unverified = Ids.empty }

let search_edges db ~visible =
  (* Only the composite primary key is needed. Do not filter on the
     stored kind in SQL: an unknown value can invalidate a returned fact. *)
  Sql.fold db ~operation:"read World search links"
    ("SELECT " ^ edge_key ^ " FROM world_edges")
    [] ~init:no_search_links (fun links stmt ->
      let include_pair add =
        match peer_endpoints stmt with
        | Some (a, b) when visible a && visible b -> Ok (add a b)
        | Some _ | None -> Ok links
      in
      match edge_kind_of_string (Sqlite3.column_text stmt 2) with
      | Some (Supersedes | Refines) -> Ok links
      | Some Contradicts ->
        include_pair (fun a b -> { links with opposing = (a, b) :: links.opposing })
      | None ->
        include_pair (fun a b -> { links with unverified = Ids.add a (Ids.add b links.unverified) }))
;;

let index db =
  Sql.rows db ~operation:"read the index"
    "SELECT entry_id, kind, title, uri, summary, facets_json, sha256, updated_seq \
     FROM world_index ORDER BY kind, entry_id"
    []
    (fun stmt ->
       let text = Sqlite3.column_text stmt in
       let* kind = text 1 |> known ~what:"index kind" index_entry_kind_of_string in
       let* facets = facets_of_text (text 5) in
       let+ sha256 = optional_text ~what:"index sha256" stmt 6 in
       { entry_id = text 0
       ; kind
       ; title = text 2
       ; uri = text 3
       ; summary = text 4
       ; facets
       ; sha256
       ; updated_seq = Sqlite3.column_int stmt 7
       })
;;

type index_inventory =
  { shared_facts : world_fact list
  ; resources : index_entry list
  }

let index_inventory db =
  let* active = facts ~include_inactive:false db in
  let+ resources = index db in
  let shared_facts = List.filter is_indexable_fact active in
  { shared_facts; resources }
;;

let latest_digest db =
  Sql.first db ~operation:"read the latest digest"
    "SELECT digest_revision, digest_sha256, fact_count, canonical_count, wiki_count, \
     resource_count, rendered \
     FROM world_digests ORDER BY digest_revision DESC LIMIT 1"
    []
    (fun stmt ->
       let text = Sqlite3.column_text stmt and int = Sqlite3.column_int stmt in
       Ok
         { digest_revision = int 0
         ; digest_sha256 = text 1
         ; fact_count = int 2
         ; canonical_count = int 3
         ; wiki_count = int 4
         ; resource_count = int 5
         ; rendered = text 6
         })
;;

let check ~base_path =
  let verdict decoded = Result.map ignore decoded |> Result.map_error error_to_string in
  let+ rows =
    World_memory_db.read ~base_path (fun db ->
      let* facts =
        Sql.rows db ~operation:"check the facts"
          (Printf.sprintf "SELECT %s FROM world_facts ORDER BY fact_id" fact_columns)
          []
          (fun stmt ->
             Ok ("world fact " ^ Sqlite3.column_text stmt 0, verdict (fact_of_row stmt)))
      in
      let+ edges =
        Sql.rows db ~operation:"check the edges"
          (Printf.sprintf "SELECT %s FROM world_edges ORDER BY created_seq, from_fact_id"
             edge_columns)
          []
          (fun stmt ->
             let from_fact_id = Sqlite3.column_text stmt 0 and to_fact_id = Sqlite3.column_text stmt 1 in
             Ok (Printf.sprintf "world edge %s -> %s" from_fact_id to_fact_id,
                 verdict (edge_of_row ~from_fact_id ~to_fact_id stmt)))
      in
      facts @ edges)
  in
  Option.value rows ~default:[]
;;
