open Keeper_memory_os_types

type lifecycle =
  | Working
  | Consolidated
  | Canonical
  | Superseded
  | Molted

let lifecycle_to_string = function
  | Working -> "working"
  | Consolidated -> "consolidated"
  | Canonical -> "canonical"
  | Superseded -> "superseded"
  | Molted -> "molted"
;;

let lifecycle_of_string = function
  | "working" -> Some Working
  | "consolidated" -> Some Consolidated
  | "canonical" -> Some Canonical
  | "superseded" -> Some Superseded
  | "molted" -> Some Molted
  | _ -> None
;;

let is_active_lifecycle = function
  | Working | Consolidated | Canonical -> true
  | Superseded | Molted -> false
;;

type invalid_lifecycle_transition =
  { from : lifecycle
  ; to_ : lifecycle
  ; reason : string
  }

let invalid_lifecycle_transition_to_string { from; to_; reason } =
  Printf.sprintf "invalid world memory lifecycle transition %s -> %s: %s"
    (lifecycle_to_string from) (lifecycle_to_string to_) reason
;;

let transition_lifecycle ~from ~to_ =
  match from, to_ with
  | (Superseded | Molted), _ ->
    Error { from; to_; reason = "terminal world lifecycle state cannot resurrect" }
  | Working, (Consolidated | Canonical | Superseded | Molted) -> Ok to_
  | Working, Working -> Error { from; to_; reason = "no-op lifecycle transition" }
  | Consolidated, (Canonical | Superseded | Molted) -> Ok to_
  | Consolidated, (Working | Consolidated) ->
    Error { from; to_; reason = "world lifecycle cannot regress" }
  | Canonical, (Superseded | Molted) -> Ok to_
  | Canonical, (Working | Consolidated | Canonical) ->
    Error { from; to_; reason = "canonical world fact can only be superseded or molted" }
;;

type edge_kind =
  | Supersedes
  | Refines
  | Contradicts
[@@deriving enumerate]

let edge_kind_to_string = function
  | Supersedes -> "supersedes"
  | Refines -> "refines"
  | Contradicts -> "contradicts"
;;

let edge_kind_of_string = function
  | "supersedes" -> Some Supersedes
  | "refines" -> Some Refines
  | "contradicts" -> Some Contradicts
  | _ -> None
;;

type proposal =
  { keeper_id : string
  ; source_fact_ids : string list
  ; board_threads : World_memory_origins.t list
  }

type provenance =
  | Proposed_by of proposal
  | Proposed_by_keepers of proposal list

let proposals_of_provenance = function
  | Proposed_by proposal -> [ proposal ]
  | Proposed_by_keepers proposals -> proposals
;;

let keepers_of_provenance provenance =
  List.map (fun (p : proposal) -> p.keeper_id) (proposals_of_provenance provenance)
;;

(* [first] and [others] hold one proposal per Keeper. Two or more are
   ordered by Keeper id. *)
let provenance_of_proposals (first : proposal) others =
  match others with
  | [] -> Proposed_by first
  | _ :: _ ->
    Proposed_by_keepers
      (List.sort
         (fun (a : proposal) (b : proposal) -> String.compare a.keeper_id b.keeper_id)
         (first :: others))
;;

let add_proposal provenance (incoming : proposal) =
  let proposals = proposals_of_provenance provenance in
  let same (p : proposal) = String.equal p.keeper_id incoming.keeper_id in
  let merged =
    match List.find_opt same proposals with
    | Some p ->
      { p with
        source_fact_ids =
          List.sort_uniq String.compare (p.source_fact_ids @ incoming.source_fact_ids)
      ; board_threads = World_memory_origins.union p.board_threads incoming.board_threads
      }
    | None -> incoming
  in
  provenance_of_proposals merged (List.filter (fun p -> not (same p)) proposals)
;;

let board_threads_key = "board_threads"

let proposal_fields ~storage (p : proposal) =
  let public =
    [ "keeper_id", `String p.keeper_id
    ; "source_fact_ids", `List (List.map (fun s -> `String s) p.source_fact_ids)
    ]
  in
  match storage, p.board_threads with
  | true, (_ :: _ as groups) ->
    (board_threads_key, `List (List.map World_memory_origins.to_json groups)) :: public
  | false, _ | true, [] -> public
;;

let encode_provenance ~storage provenance =
  let proposal_fields = proposal_fields ~storage in
  match provenance with
  | Proposed_by proposal -> `Assoc (("kind", `String "proposed_by") :: proposal_fields proposal)
  | Proposed_by_keepers proposals ->
    `Assoc
      [ "kind", `String "proposed_by_keepers"
      ; "proposals", `List (List.map (fun p -> `Assoc (proposal_fields p)) proposals)
      ]
;;

let provenance_to_json = encode_provenance ~storage:false
let stored_provenance = encode_provenance ~storage:true

let string_list_of_json = function
  | `List items ->
    let rec loop acc = function
      | [] -> Ok (List.rev acc)
      | `String s :: rest -> loop (s :: acc) rest
      | _ -> Error "expected string array"
    in
    loop [] items
  | _ -> Error "expected JSON array"
;;

let proposal_of_fields fields =
  let open Result.Syntax in
  match List.assoc_opt "keeper_id" fields, List.assoc_opt "source_fact_ids" fields with
  | Some (`String keeper_id), Some ids_json ->
    let* source_fact_ids = string_list_of_json ids_json in
    let+ board_threads =
      match List.filter_map (fun (key, value) ->
        if String.equal key board_threads_key then Some value else None) fields with
      | [] -> Ok []
      | [ `List (_ :: _ as groups) ] when source_fact_ids <> [] ->
        let* roots = Masc_result_list.map World_memory_origins.of_json groups in
        if roots = World_memory_origins.union roots [] then Ok roots
        else Error "expected distinct source groups in order"
      | _ :: _ -> Error "invalid Board source groups"
    in
    { keeper_id; source_fact_ids; board_threads }
  | _ -> Error "invalid proposal"
;;

let validate_provenance provenance =
  let rec ordered (prev : proposal) = function
    | [] -> true
    | (next : proposal) :: rest ->
      String.compare prev.keeper_id next.keeper_id < 0 && ordered next rest
  in
  match provenance with
  | Proposed_by _ -> Ok ()
  | Proposed_by_keepers (first :: (_ :: _ as rest)) when ordered first rest -> Ok ()
  | Proposed_by_keepers _ ->
    Error "proposed_by_keepers needs two or more Keepers in Keeper id order"
;;

let provenance_of_json = function
  | `Assoc fields ->
    (match List.assoc_opt "kind" fields with
     | Some (`String "proposed_by") ->
       Result.map (fun proposal -> Proposed_by proposal) (proposal_of_fields fields)
     | Some (`String "proposed_by_keepers") ->
       (match List.assoc_opt "proposals" fields with
        | Some (`List items) ->
          let rec decode acc = function
            | [] -> Ok (List.rev acc)
            | `Assoc proposal_json :: rest ->
              Result.bind (proposal_of_fields proposal_json) (fun p -> decode (p :: acc) rest)
            | _ :: _ -> Error "invalid proposal"
          in
          Result.bind (decode [] items) (fun proposals ->
            let provenance = Proposed_by_keepers proposals in
            Result.map (fun () -> provenance) (validate_provenance provenance))
        | _ -> Error "invalid proposed_by_keepers provenance")
     | _ -> Error "unknown provenance kind")
  | _ -> Error "provenance must be a JSON object"
;;

type scope =
  | Private of string
  | Shared of string

let scope_to_string = function
  | Private owner -> "keeper:" ^ owner
  | Shared scope -> scope

type world_fact =
  { fact_id : string
  ; claim : string
  ; category : category
  ; facets : string list
  ; scope : scope
  ; provenance : provenance
  ; lifecycle : lifecycle
  ; revision : int
  ; created_seq : int
  ; updated_seq : int
  }

let max_scope_bytes = 128
let max_claim_bytes = 2_048
let max_facet_bytes = 64
let max_facets_per_fact = 16
let max_change_log_summary_bytes = 256

let has_any_control_char s =
  let len = String.length s in
  let rec loop i =
    if i >= len
    then false
    else (
      let code = Char.code (String.unsafe_get s i) in
      if code < 0x20 || code = 0x7f then true else loop (i + 1))
  in
  loop 0
;;

let has_disallowed_claim_control_char s =
  let len = String.length s in
  let rec loop i =
    if i >= len
    then false
    else (
      let c = String.unsafe_get s i in
      let code = Char.code c in
      if (code < 0x20 && c <> '\t' && c <> '\n' && c <> '\r') || code = 0x7f
      then true
      else loop (i + 1))
  in
  loop 0
;;

(* The one scope decoder. A [keeper:]/[private:] prefix (case-insensitive,
   after trimming) names a Keeper-private scope and the remainder must be
   an owner that [is_owner] takes -- anything else is refused rather than
   judged by prefix spellings at each reader. Every other non-empty bounded
   scope is workspace-shared. *)
let decode_scope ~is_owner raw =
  if has_any_control_char raw
  then Error "world memory scope must not contain control characters or newlines"
  else (
    let trimmed = String.trim raw in
    if String.equal trimmed ""
    then Error "world memory scope must not be empty"
    else if String.length trimmed > max_scope_bytes
    then
      Error
        (Printf.sprintf "world memory scope exceeds %d-byte limit (%d bytes)"
           max_scope_bytes (String.length trimmed))
    else (
      let lower = String.lowercase_ascii trimmed in
      let owner_of_prefix prefix =
        let plen = String.length prefix in
        if String.starts_with ~prefix lower
        then Some (String.trim (String.sub trimmed plen (String.length trimmed - plen)))
        else None
      in
      match (match owner_of_prefix "keeper:" with
             | Some _ as owner -> owner
             | None -> owner_of_prefix "private:") with
      | None -> Ok (Shared trimmed)
      | Some owner when is_owner owner -> Ok (Private owner)
      | Some _ ->
          Error (Printf.sprintf "world memory scope names an invalid keeper: %S" trimmed)))
;;

let scope_of_string =
  decode_scope ~is_owner:(fun owner -> Result.is_ok (Keeper_id.Keeper_name.of_string owner))
;;

(* A row keeps the owner it was written with. That name is compared with the
   name of a reader and opens no file, so one that the rule for Keepers has
   refused since then keeps the row private. Refused here, it would fail every
   read of the store. *)
let scope_of_stored = decode_scope ~is_owner:(fun owner -> not (String.equal owner ""))

let private_scope_owner = function
  | Private owner -> Some owner
  | Shared _ -> None

let is_private_scope scope = Option.is_some (private_scope_owner scope)

let is_indexable_fact (fact : world_fact) =
  is_active_lifecycle fact.lifecycle && not (is_private_scope fact.scope)
;;

(* 0 is the lifecycle a fact is most trusted in. *)
let lifecycle_rank = function
  | Canonical -> 0
  | Consolidated -> 1
  | Working -> 2
  | Superseded -> 3
  | Molted -> 4
;;

let stronger_lifecycle a b = if lifecycle_rank b < lifecycle_rank a then b else a
let fact_prefix = "wf-"
let fact_digits = 24

let is_world_fact_id id =
  let start = String.length fact_prefix in
  String.length id = start + fact_digits && String.starts_with ~prefix:fact_prefix id
  && String.for_all (function '0' .. '9' | 'a' .. 'f' -> true | _ -> false)
       (String.sub id start fact_digits)
;;

let fact_readable ~reads_keeper (fact : world_fact) =
  List.for_all reads_keeper (keepers_of_provenance fact.provenance)
  && Option.for_all reads_keeper (private_scope_owner fact.scope)
;;

let scrub_provenance ~reads_keeper provenance =
  let scrub (p : proposal) =
    if reads_keeper p.keeper_id then p else { p with source_fact_ids = []; board_threads = [] }
  in
  match provenance with
  | Proposed_by proposal -> Proposed_by (scrub proposal)
  | Proposed_by_keepers proposals -> Proposed_by_keepers (List.map scrub proposals)
;;

let scrub_fact ~reads_keeper fact =
  { fact with provenance = scrub_provenance ~reads_keeper fact.provenance }
;;

let validate_facet raw =
  if has_any_control_char raw
  then Error "world memory facet must not contain control characters or newlines"
  else (
    let trimmed = String.trim raw in
    if String.equal trimmed ""
    then Error "world memory facet must not be empty"
    else if String.length trimmed > max_facet_bytes
    then
      Error
        (Printf.sprintf "world memory facet exceeds %d-byte limit (%d bytes)"
           max_facet_bytes (String.length trimmed))
    else Ok trimmed)
;;

let validate_facets facets =
  let rec loop acc = function
    | [] ->
      let unique = List.sort_uniq String.compare acc in
      if List.length unique > max_facets_per_fact
      then
        Error
          (Printf.sprintf "world memory fact exceeds %d-facet limit (%d facets)"
             max_facets_per_fact (List.length unique))
      else Ok unique
    | raw :: rest ->
      (match validate_facet raw with
       | Error _ as err -> err
       | Ok facet -> loop (facet :: acc) rest)
  in
  loop [] facets
;;

let validate_claim raw =
  if has_disallowed_claim_control_char raw
  then Error "world memory claim must not contain NUL or control characters"
  else (
    let trimmed = String.trim raw in
    if String.equal trimmed ""
    then Error "world memory claim must not be empty"
    else if String.length trimmed > max_claim_bytes
    then
      Error
        (Printf.sprintf "world memory claim exceeds %d-byte limit (%d bytes)"
           max_claim_bytes (String.length trimmed))
    else Ok trimmed)
;;

let fact_id fields =
  let hex = Agent_core_sha256.hex (Yojson.Safe.to_string (`List fields)) in
  fact_prefix ^ String.sub hex 0 fact_digits
;;

let fact_id_of_claim ~scope ~claim =
  fact_id [ `String (scope_to_string scope); `String (String.trim claim) ]
;;

let fact_id_of_reproposal ~scope ~claim (proposal : proposal) =
  let sources = List.sort_uniq String.compare proposal.source_fact_ids in
  fact_id [ `String "reproposal"; `String (scope_to_string scope); `String (String.trim claim)
          ; `String proposal.keeper_id; `List (List.map (fun id -> `String id) sources) ]
;;

(* The fact a shared ledger claim names (RFC
   world-promotion-joins-the-ledger-claim §3.1): promotions whose source facts
   the curator classified into one ledger claim are one world fact, whatever
   their texts say. *)
let fact_id_of_shared_claim ~scope ~claim_id =
  fact_id [ `String "shared_claim"; `String (scope_to_string scope); `String claim_id ]
;;

type shared_claim =
  { claim_id : string
  ; corroborated : bool
  }

let world_fact_to_json (f : world_fact) =
  `Assoc
    [ "fact_id", `String f.fact_id
    ; "claim", `String f.claim
    ; "category", `String (category_to_string f.category)
    ; "facets", `List (List.map (fun s -> `String s) f.facets)
    ; "scope", `String (scope_to_string f.scope)
    ; "provenance", provenance_to_json f.provenance
    ; "lifecycle", `String (lifecycle_to_string f.lifecycle)
    ; "revision", `Int f.revision
    ; "created_seq", `Int f.created_seq
    ; "updated_seq", `Int f.updated_seq
    ]
;;

type world_edge =
  { from_fact_id : string
  ; to_fact_id : string
  ; kind : edge_kind
  ; reason : string
  ; created_seq : int
  }

let check_edge_endpoints ~from_fact_id ~to_fact_id =
  if String.equal from_fact_id to_fact_id then Error "a World edge needs two distinct facts"
  else Ok ()
;;

let world_edge_to_json (e : world_edge) =
  `Assoc
    [ "from_fact_id", `String e.from_fact_id
    ; "to_fact_id", `String e.to_fact_id
    ; "kind", `String (edge_kind_to_string e.kind)
    ; "reason", `String e.reason
    ; "created_seq", `Int e.created_seq
    ]
;;

type index_entry_kind =
  | Wiki_page
  | Mcp_resource

let index_entry_kind_to_string = function
  | Wiki_page -> "wiki_page"
  | Mcp_resource -> "mcp_resource"
;;

let index_entry_kind_of_string = function
  | "wiki_page" -> Some Wiki_page
  | "mcp_resource" -> Some Mcp_resource
  | _ -> None
;;

type fts_entry_kind =
  | Fts_world_fact
  | Fts_indexed of index_entry_kind

let fts_entry_kind_to_string = function
  | Fts_world_fact -> "world_fact"
  | Fts_indexed kind -> index_entry_kind_to_string kind
;;

let fts_entry_kind_of_string = function
  | "world_fact" -> Some Fts_world_fact
  | word ->
      (match index_entry_kind_of_string word with
       | Some kind -> Some (Fts_indexed kind)
       | None -> None)
;;

type index_entry =
  { entry_id : string
  ; kind : index_entry_kind
  ; title : string
  ; uri : string
  ; summary : string
  ; facets : string list
  ; sha256 : string option
  ; updated_seq : int
  }

let strip_query_and_fragment raw =
  let cut sep s =
    match String.index_opt s sep with
    | Some idx -> String.sub s 0 idx
    | None -> s
  in
  raw |> cut '?' |> cut '#'
;;

let index_entry_readable ~reads_keeper ~(facts : world_fact list) =
  let fact_ids =
    List.fold_left
      (fun ids (fact : world_fact) -> Set_util.StringSet.add fact.fact_id ids)
      Set_util.StringSet.empty facts
  in
  fun (entry : index_entry) ->
  let uri = String.trim entry.uri in
  let lower = String.lowercase_ascii uri in
  let keeper_prefix = "masc://keepers/" in
  let fact_prefix = "masc://world-memory/facts/" in
  let first_segment prefix =
    let prefix_len = String.length prefix in
    let rest = String.sub uri prefix_len (String.length uri - prefix_len) in
    match String.split_on_char '/' rest with
    | raw :: _ ->
      let cleaned = strip_query_and_fragment raw |> Uri.pct_decode in
      if String.equal cleaned "" then None else Some cleaned
    | [] -> None
  in
  let uri_readable =
    if String.starts_with ~prefix:keeper_prefix lower then
      match first_segment keeper_prefix with
      | Some keeper -> reads_keeper keeper
      | None -> false
    else if String.starts_with ~prefix:fact_prefix lower then
      match first_segment fact_prefix with
      | Some fact_id -> Set_util.StringSet.mem fact_id fact_ids
      | None -> false
    else true
  in
  let scope_readable value =
    match scope_of_stored value with
    | Ok (Private owner) -> reads_keeper owner
    | Ok (Shared _) | Error _ -> true
  in
  uri_readable
  && scope_readable entry.entry_id
  && List.for_all scope_readable entry.facets
;;

let index_entry_to_json (e : index_entry) =
  `Assoc
    [ "entry_id", `String e.entry_id
    ; "kind", `String (index_entry_kind_to_string e.kind)
    ; "title", `String e.title
    ; "uri", `String e.uri
    ; "summary", `String e.summary
    ; "facets", `List (List.map (fun s -> `String s) e.facets)
    ; "sha256", Option.fold ~none:`Null ~some:(fun s -> `String s) e.sha256
    ; "updated_seq", `Int e.updated_seq
    ]
;;

type world_digest =
  { digest_revision : int
  ; digest_sha256 : string
  ; fact_count : int
  ; canonical_count : int
  ; wiki_count : int
  ; resource_count : int
  ; rendered : string
  }

let world_digest_to_json (d : world_digest) =
  `Assoc
    [ "digest_revision", `Int d.digest_revision
    ; "digest_sha256", `String d.digest_sha256
    ; "fact_count", `Int d.fact_count
    ; "canonical_count", `Int d.canonical_count
    ; "wiki_count", `Int d.wiki_count
    ; "resource_count", `Int d.resource_count
    ; "rendered", `String d.rendered
    ]
;;

type change_event_kind =
  | Fact_upserted
  | Fact_lifecycle_changed
  | Edge_added
  | Index_upserted
  | Digest_committed

let change_event_kind_to_string = function
  | Fact_upserted -> "fact_upserted"
  | Fact_lifecycle_changed -> "fact_lifecycle_changed"
  | Edge_added -> "edge_added"
  | Index_upserted -> "index_upserted"
  | Digest_committed -> "digest_committed"
;;

let change_event_kind_of_string = function
  | "fact_upserted" -> Some Fact_upserted
  | "fact_lifecycle_changed" -> Some Fact_lifecycle_changed
  | "edge_added" -> Some Edge_added
  | "index_upserted" -> Some Index_upserted
  | "digest_committed" -> Some Digest_committed
  | _ -> None
;;

type fact_version =
  { version_scope : scope
  ; version_text : string
  ; version_lifecycle : lifecycle
  ; version_revision : int
  }

type change_evidence =
  | Fact_written of { previous : fact_version option; current : fact_version }
  | Edge_written of
      { from_fact_id : string
      ; from_scope : scope
      ; to_fact_id : string
      ; to_scope : scope
      }

let fact_version (fact : world_fact) =
  { version_scope = fact.scope
  ; version_text = fact.claim
  ; version_lifecycle = fact.lifecycle
  ; version_revision = fact.revision
  }
;;

let fact_version_to_json (fact : fact_version) =
  `Assoc
    [ "scope", `String (scope_to_string fact.version_scope)
    ; "claim", `String fact.version_text
    ; "lifecycle", `String (lifecycle_to_string fact.version_lifecycle)
    ; "revision", `Int fact.version_revision
    ]
;;

let change_evidence_to_json = function
  | Fact_written { previous; current } ->
    `Assoc
      [ "kind", `String "fact"
      ; "previous", Option.fold ~none:`Null ~some:fact_version_to_json previous
      ; "current", fact_version_to_json current
      ]
  | Edge_written { from_fact_id; from_scope; to_fact_id; to_scope } ->
    `Assoc
      [ "kind", `String "edge"
      ; "from_fact_id", `String from_fact_id
      ; "from_scope", `String (scope_to_string from_scope)
      ; "to_fact_id", `String to_fact_id
      ; "to_scope", `String (scope_to_string to_scope)
      ]
;;

let change_evidence_of_json (json : Yojson.Safe.t) =
  let open Result.Syntax in
  let open Yojson.Safe.Util in
  let fact_version json =
    let* scope = json |> member "scope" |> to_string |> scope_of_stored in
    let claim = json |> member "claim" |> to_string in
    let revision = json |> member "revision" |> to_int in
    match json |> member "lifecycle" |> to_string |> lifecycle_of_string with
    | Some lifecycle when revision > 0 -> Ok { version_scope = scope; version_text = claim; version_revision = revision; version_lifecycle = lifecycle }
    | Some _ | None -> Error "invalid fact version in world change evidence"
  in
  try
    match json |> member "kind" |> to_string with
    | "fact" ->
      let* current = fact_version (member "current" json) in
      (match List.assoc_opt "previous" (to_assoc json) with
       | Some `Null when current.version_revision = 1 ->
         Ok (Fact_written { previous = None; current })
       | Some `Null | None -> Error "missing previous fact version in world change evidence"
       | Some value ->
         let* previous = fact_version value in
         if previous.version_revision = current.version_revision - 1
         then Ok (Fact_written { previous = Some previous; current })
         else Error "nonconsecutive fact versions in world change evidence")
    | "edge" ->
      let text key = json |> member key |> to_string in
      let from_fact_id = text "from_fact_id" in
      let* from_scope = text "from_scope" |> scope_of_stored in
      let to_fact_id = text "to_fact_id" in
      let* to_scope = text "to_scope" |> scope_of_stored in
      Ok (Edge_written { from_fact_id; from_scope; to_fact_id; to_scope })
    | _ -> Error "unknown world change evidence kind"
  with Yojson.Safe.Util.Type_error _ -> Error "invalid world change evidence"
;;

type change_event =
  { seq : int
  ; kind : change_event_kind
  ; target_id : string
  ; summary : string
  ; actor : string
  ; recorded_at : float
  ; evidence : change_evidence option
  }

let change_event_to_json (ev : change_event) =
  `Assoc
    [ "seq", `Int ev.seq
    ; "kind", `String (change_event_kind_to_string ev.kind)
    ; "target_id", `String ev.target_id
    ; "summary", `String ev.summary
    ; "actor", `String ev.actor
    ; "recorded_at", (if Float.is_finite ev.recorded_at then `Float ev.recorded_at else `Null)
    ; "evidence", Option.fold ~none:`Null ~some:change_evidence_to_json ev.evidence
    ]
;;

type search_hit =
  { entry_type : fts_entry_kind
  ; target_id : string
  ; title : string
  ; body : string
  ; score : float
  ; matched_terms : Workspace_memory_terms.evidence
  ; conflicting_fact_ids : string list
  }

let search_hit_fields (h : search_hit) =
  [ "entry_type", `String (fts_entry_kind_to_string h.entry_type)
  ; "target_id", `String h.target_id
  ; "title", `String h.title
  ; "body", `String h.body
  ]
  @ Workspace_memory_terms.fields h.matched_terms
;;
