open Result.Syntax
open World_memory_types
module Sql = World_memory_db.Sql

let max_rendered_bytes = 8_192
let max_retained = 64

(* The text shows the first facts only. The id breaks ties, so that the order
   does not depend on what was read first. *)
let facts_by_rank (facts : world_fact list) =
  let order (a : world_fact) (b : world_fact) =
    match Int.compare (lifecycle_rank a.lifecycle) (lifecycle_rank b.lifecycle) with
    | 0 ->
      (match Int.compare b.updated_seq a.updated_seq with
       | 0 -> String.compare a.fact_id b.fact_id
       | later -> later)
    | rank -> rank
  in
  List.sort order facts
;;

type kinds =
  { wiki : int
  ; artifacts : int
  ; resources : int
  }

let kinds (entries : index_entry list) =
  List.fold_left
    (fun kinds (entry : index_entry) ->
       match entry.kind with
       | Wiki_page -> { kinds with wiki = kinds.wiki + 1 }
       | Artifact -> { kinds with artifacts = kinds.artifacts + 1 }
       | Mcp_resource -> { kinds with resources = kinds.resources + 1 })
    { wiki = 0; artifacts = 0; resources = 0 }
    entries
;;

let newest_seq ~(facts : world_fact list) ~(entries : index_entry list) =
  let newest = List.fold_left (fun seq (fact : world_fact) -> max seq fact.updated_seq) 0 facts in
  List.fold_left (fun seq (entry : index_entry) -> max seq entry.updated_seq) newest entries
;;

let one_line = String.map (fun c -> if Char.code c < 0x20 || Char.code c = 0x7f then ' ' else c)

(* Keep the lifecycle ordering, including when the omission count needs
   more space. Do not format the tail of a large workspace for every turn. *)
let within ?(size = fun line -> 1 + String.length line) ~bytes ~rest ~render rows =
  let rec finish shown used count =
    let notice = Printf.sprintf "- ... (+%d more %s)" count rest in
    if used + size notice <= bytes
    then List.rev (notice :: shown)
    else
      match shown with
      | [] -> []
      | line :: earlier -> finish earlier (used - size line) (count + 1)
  in
  let rec take shown used = function
    | [] -> List.rev shown
    | row :: later ->
      let line = render row in
      let next = used + size line in
      if next <= bytes
      then take (line :: shown) next later
      else finish shown used (1 + List.length later)
  in
  take [] 0 rows
;;

(* The hash covers what the bounded text leaves out. *)
let sha256 ~facts ~entries =
  let add_fact hash (fact : world_fact) =
    Agent_core_sha256.feed_string hash
      (Printf.sprintf "F|%s|%s|%s|%s|%d\n" fact.fact_id (lifecycle_to_string fact.lifecycle)
         (scope_to_string fact.scope) fact.claim fact.revision)
  and add_entry hash (entry : index_entry) =
    (* Summaries and facets affect search and the rendered topics even
       when the URI and the underlying artifact hash are unchanged. *)
    Agent_core_sha256.feed_string hash
      ("I|" ^ Yojson.Safe.to_string (index_entry_to_json entry) ^ "\n")
  in
  (* Recommit legacy unbounded renderings once, even in a workspace
     with no index entries. Row identity alone cannot detect that change. *)
  let seed = Agent_core_sha256.feed_string (Agent_core_sha256.init ()) "world-briefing-v2\n" in
  let hash = List.fold_left add_fact seed facts in
  List.fold_left add_entry hash entries |> Agent_core_sha256.get |> Agent_core_sha256.to_hex
;;

let fact_line (fact : world_fact) =
  Printf.sprintf "- [%s|%s|%s] (%s) %s" (lifecycle_to_string fact.lifecycle)
    (scope_to_string fact.scope)
    (Keeper_memory_os_types.category_to_string fact.category)
    fact.fact_id (one_line fact.claim)
;;

let max_topics = 12

let index_line kinds (entries : index_entry list) =
  let topics =
    (* Wiki tags have no facet byte limit. Apply the World contract only
       to this optional preview, leaving the search index intact. *)
    List.concat_map (fun (entry : index_entry) -> entry.facets) entries
    |> List.filter_map (fun tag -> Result.to_option (validate_facet tag))
    |> List.sort_uniq String.compare
    |> List.take max_topics
  in
  Printf.sprintf
    "- [index_summary] wiki=%d published_artifacts=%d mcp_resources=%d%s (query masc://world-memory/index)"
    kinds.wiki kinds.artifacts kinds.resources
    (match topics with
     | [] -> ""
     | _ :: _ -> " topics=[" ^ String.concat ", " topics ^ "]")
;;

(* The digest of these facts and entries as this revision, and its header line. *)
let digest ~revision ~facts ~entries =
  let facts = facts_by_rank facts in
  let entries =
    List.sort (fun (a : index_entry) (b : index_entry) -> String.compare a.entry_id b.entry_id)
      entries
  in
  let kinds = kinds entries in
  let sha256 = sha256 ~facts ~entries in
  let fact_count = List.length facts in
  let canonical_count =
    List.length (List.filter (fun (fact : world_fact) -> fact.lifecycle = Canonical) facts)
  in
  let header =
    Printf.sprintf
      "MASC World Memory Digest (rev=%d; sha256=%s; facts=%d canonical=%d; wiki=%d artifacts=%d resources=%d):"
      revision (String.sub sha256 0 12) fact_count canonical_count kinds.wiki kinds.artifacts
      kinds.resources
  in
  let body =
    match facts, entries with
    | [], [] -> [ "No active world memory entries." ]
    | _ :: _, _ | _, _ :: _ ->
      let index_line = index_line kinds entries in
      within
        ~bytes:(max_rendered_bytes - String.length header - 1 - String.length index_line)
        ~rest:
          "active world fact(s); query masc://world-memory/claims or keeper_workspace_memory_read"
        ~render:fact_line facts
      @ [ index_line ]
  in
  ( header
  , { digest_revision = revision
    ; digest_sha256 = sha256
    ; fact_count
    ; canonical_count
    ; wiki_count = kinds.wiki
    ; artifact_count = kinds.artifacts
    ; resource_count = kinds.resources
    ; rendered = String.concat "\n" (header :: body)
    } )
;;

let of_visible ({ visible_facts = facts; visible_entries = entries } : World_memory_snapshot.visible) =
  match newest_seq ~facts ~entries with
  | 0 -> None
  | revision ->
    let (_ : string), digest = digest ~revision ~facts ~entries in
    Some digest
;;

let for_reader ~reads_keeper (snapshot : World_memory_snapshot.t) =
  World_memory_snapshot.visible ~reads_keeper ~facts:snapshot.facts ~entries:snapshot.entries
  |> of_visible
;;

let store db ~now ~actor ~header (digest : world_digest) =
  let int = World_memory_db.int in
  let* () =
    Sql.run db ~operation:"write a digest"
      "INSERT INTO world_digests(digest_revision, digest_sha256, fact_count, canonical_count, \
       wiki_count, artifact_count, resource_count, rendered) \
       VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)"
      [ int digest.digest_revision
      ; Sqlite3.Data.TEXT digest.digest_sha256
      ; int digest.fact_count
      ; int digest.canonical_count
      ; int digest.wiki_count
      ; int digest.artifact_count
      ; int digest.resource_count
      ; Sqlite3.Data.TEXT digest.rendered
      ]
  in
  let* () =
    Sql.run db ~operation:"remove old digests"
      "DELETE FROM world_digests WHERE digest_revision <= ?1"
      [ int (digest.digest_revision - max_retained) ]
  in
  let* seq = World_memory_db.next_seq db in
  World_memory_change_log.append db ~seq ~kind:Digest_committed ~evidence:None
    ~target_id:(Printf.sprintf "digest-rev-%d" digest.digest_revision)
    ~summary:header ~actor ~now
;;

let commit_inventory_on db ~now ~actor
    ({shared_facts = facts; resources = entries} : World_memory_rows.index_inventory) =
  let* latest = World_memory_rows.latest_digest db in
  let revision =
    Option.fold latest ~none:1 ~some:(fun (latest : world_digest) -> latest.digest_revision + 1)
  in
  let header, next = digest ~revision ~facts ~entries in
  match latest with
  | Some latest when String.equal latest.digest_sha256 next.digest_sha256 -> Ok (latest, false)
  | Some _ | None ->
    let+ () = store db ~now ~actor ~header next in
    next, true
;;

let commit_on db ~now ~actor =
  let* inventory = World_memory_rows.index_inventory db in
  commit_inventory_on db ~now ~actor inventory
;;

let commit ~base_path ~now ~actor () =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
    World_memory_db.write ~base_path ~now ~actor (commit_on ~now ~actor))
;;
