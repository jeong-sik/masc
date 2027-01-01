module Ledger = Workspace_memory_ledger
module Context = Workspace_memory_context
module String_map = Map.Make (String)

module Fact_map = Ledger.Fact_map

open Result.Syntax

(* Both the full view and the summary must bind their payload to the observed
   descriptor. An atomic writer may replace the file between these reads. *)
let load_observed ~load ~base_path ~ledger_sha256 =
  let* ledger = load ~base_path in
  if Ledger.sha256 ledger <> ledger_sha256
  then Error "workspace ledger changed during the read"
  else Ok ledger

let current_facts ~base_path ledger =
  match Context.collect ~base_path with
  | Error detail -> Error detail
  | Ok context ->
    Ok (context, (Ledger.reconcile ledger (Context.keepers context)).current_facts)

let build_unavailable_table context =
  let keepers = Context.keepers context in
  let tbl = Hashtbl.create (max 16 (List.length keepers * 2)) in
  List.iter
    (fun (row : Context.keeper) ->
       if not (Hashtbl.mem tbl row.keeper_id) then Hashtbl.add tbl row.keeper_id row)
    keepers;
  tbl

let store_unavailable_in_table (tbl : (string, Context.keeper) Hashtbl.t) = function
  | Ledger.Ordinary { keeper_id; _ } ->
    (match Hashtbl.find_opt tbl keeper_id with
     | Some ({ ordinary = Context.Unavailable _; _ } : Context.keeper) -> true
     | Some ({ ordinary = (Context.Missing | Context.Available _); _ } : Context.keeper)
     | None -> false)
  | Ledger.Source_bound { keeper_id; _ } ->
    (match Hashtbl.find_opt tbl keeper_id with
     | Some ({ source_bound = Context.Unavailable _; _ } : Context.keeper) -> true
     | Some ({ source_bound = (Context.Missing | Context.Available _); _ } : Context.keeper)
     | None -> false)

type source_state = Source_present | Source_absent | Source_unavailable

let source_state_to_string = function
  | Source_present -> "present"
  | Source_absent -> "absent"
  | Source_unavailable -> "unavailable"
;;

type fact_row =
  { fact : Ledger.fact_ref
  ; disposition : Ledger.disposition
  ; current_claim : string option
  ; source_state : source_state
  }

type source_resolution =
  | Sources_resolved
  | Sources_unavailable of string

type view =
  | Ledger_missing
  | Ledger_available of
      { ledger_sha256 : string
      ; source_resolution : source_resolution
      ; ledger : Ledger.t
      ; facts : fact_row list
      }

type captured = (string * Ledger.t) option

let classifications snapshot = Option.map snd snapshot

let capture ~base_path =
  match Ledger.observe_curator ~base_path with
  | Ledger.Missing -> Ok None
  | Ledger.Unavailable detail -> Error detail
  | Ledger.Available descriptor ->
    let* ledger = load_observed ~load:Ledger.load ~base_path
        ~ledger_sha256:descriptor.ledger_sha256 in
    Ok (Some (descriptor.ledger_sha256, ledger))

let resolve ~base_path = function
  | None -> Ledger_missing
  | Some (ledger_sha256, ledger) ->
    let current = current_facts ~base_path ledger in
    let current_by_ref, unavailable_tbl =
      match current with
      | Error _ -> Fact_map.empty, None
      | Ok (context, rows) ->
        let map =
          List.fold_left
            (fun acc (row : Ledger.pending_fact) ->
               Fact_map.add row.fact row.claim acc)
            Fact_map.empty rows
        in
        map, Some (build_unavailable_table context)
    in
    let facts =
      List.map (fun (fact, disposition) ->
        let observed = Fact_map.find_opt fact current_by_ref in
        let source_state = match observed, unavailable_tbl with
          | Some _, _ -> Source_present
          | None, None -> Source_unavailable
          | None, Some tbl when store_unavailable_in_table tbl fact -> Source_unavailable
          | None, Some _ -> Source_absent in
        { fact; disposition; current_claim = observed; source_state })
        (Ledger.dispositions ledger) in
    Ledger_available
      { ledger_sha256
      ; source_resolution = (match current with
          | Ok _ -> Sources_resolved
          | Error detail -> Sources_unavailable detail)
      ; ledger
      ; facts }

let observe ~base_path =
  Result.map (resolve ~base_path) (capture ~base_path)

let for_reader ~reads_keeper = function
  | Ledger_missing -> Ledger_missing
  | Ledger_available { ledger_sha256 = _; source_resolution; ledger; facts } ->
    let ledger = Ledger.for_reader ~reads_keeper ledger in
    let facts =
      List.filter (fun row -> Option.is_some (Ledger.disposition ledger row.fact)) facts in
    Ledger_available { ledger_sha256 = Ledger.sha256 ledger; source_resolution; ledger; facts }

let source_resolution_to_json = function
  | Sources_resolved -> `Assoc ["status", `String "available"]
  | Sources_unavailable detail ->
    `Assoc ["status", `String "unavailable"; "detail", `String detail]

let observation_fields row =
  [ "current_claim", Json_encode.option (fun text -> `String text) row.current_claim
  ; "source_state", `String (source_state_to_string row.source_state)
  ]

let view_to_json = function
  | Ledger_missing -> `Assoc ["status", `String "missing"]
  | Ledger_available { ledger_sha256; source_resolution; ledger; facts } ->
    let ledger_json = Ledger.to_json ledger in
    let fact_jsons =
      ledger_json |> Yojson.Safe.Util.member "facts" |> Yojson.Safe.Util.to_list in
    let enriched = List.map2 (fun row json ->
      match json with
      | `Assoc fields -> `Assoc (fields @ observation_fields row)
      | _ -> json)
      facts fact_jsons in
    `Assoc
      [ "status", `String "available"
      ; "semantic_verification", `String "not_performed"
      ; "ledger_sha256", `String ledger_sha256
      ; "source_resolution", source_resolution_to_json source_resolution
      ; "ledger", (match ledger_json with
          | `Assoc fields -> `Assoc (List.map (fun (key, value) ->
              if key = "facts" then key, `List enriched else key, value) fields)
          | json -> json) ]

let read ~base_path = Result.map view_to_json (observe ~base_path)

type entry_kind = Claim | Conflict

type entry =
  { id : string
  ; text : string
  ; members : fact_row list
  }

(* Ids are scoped to their kind. Membership comes from the disposition of
   the authorized row, never its wording or the position in a JSON array. *)
let index kind ~disposition rows =
  List.fold_left
    (fun map row ->
       match kind, disposition row with
       | Claim, Ledger.Claim_member id | Conflict, Ledger.Conflict_member id ->
         String_map.update id (fun old -> Some (row :: Option.value old ~default:[])) map
       | Claim, Ledger.Conflict_member _ | Conflict, Ledger.Claim_member _
       | _, Ledger.Excluded _ -> map)
    String_map.empty (List.rev rows)
;;

let members index id = Option.value (String_map.find_opt id index) ~default:[]

let descriptions = function Claim -> Ledger.claims | Conflict -> Ledger.conflicts

let entries kind = function
  | Ledger_missing -> []
  | Ledger_available { ledger; facts; _ } ->
    let by_id = index kind ~disposition:(fun row -> row.disposition) facts in
    List.map (fun (id, text) -> { id; text; members = members by_id id }) (descriptions kind ledger)
;;

let summary_projection ?(include_claims = true) ~ledger_sha256 ledger =
  let facts = Ledger.dispositions ledger in
  let rows kind =
    let by_id = index kind ~disposition:snd facts in
    List.map (fun (id, text) ->
      let references = members by_id id
        |> List.map (fun (fact, _) -> Ledger.fact_ref_to_json fact) in
      `Assoc ["id", `String id; "text", `String text; "members", `List references])
      (descriptions kind ledger)
  in
  `Assoc
    ([ "status", `String "available"
     ; "semantic_verification", `String "not_performed"
     ; "ledger_sha256", `String ledger_sha256
     ]
     @ (if include_claims then ["claims", `List (rows Claim)] else [])
     @ [ "conflicts", `List (rows Conflict)
       ; "classified_count", `Int (List.length facts)
       ])
;;

let summary_read ~include_claims ~load ~reads_keeper ~base_path =
  match Ledger.observe_curator ~base_path with
  | Ledger.Missing -> Ok (`Assoc ["status", `String "missing"])
  | Ledger.Unavailable detail -> Error detail
  | Ledger.Available descriptor ->
    let* ledger = load_observed ~load ~base_path
        ~ledger_sha256:descriptor.ledger_sha256 in
    let shown = Ledger.for_reader ~reads_keeper ledger in
    Ok (summary_projection ~include_claims ~ledger_sha256:(Ledger.sha256 shown) shown)

let summary_with_load = summary_read ~include_claims:true
let summary = summary_with_load ~load:Ledger.load
let conflicts = summary_read ~include_claims:false ~load:Ledger.load

let schema = "workspace.memory.inventory.v1"

let ordinary_absence_json ~reads_keeper ~base_path ledger =
  match Context.collect ~base_path with
  | Error detail -> `Assoc ["status", `String "unavailable"; "detail", `String detail]
  | Ok context ->
    let keepers =
      List.filter
        (fun (row : Context.keeper) -> reads_keeper row.keeper_id)
        (Context.keepers context)
    in
    let status, (counts : Ledger.ordinary_absence_counts), extra =
      match Ledger.ordinary_absence ledger keepers with
      | Ledger.Complete counts -> "complete", counts, []
      | Ledger.Partial { counts; unavailable_stores } ->
        "partial", counts, ["unavailable_stores", `Int unavailable_stores] in
    `Assoc (["status", `String status; "facts", `Int counts.facts;
             "absent", `Int counts.absent; "available_stores", `Int counts.available_stores;
             "missing_stores", `Int counts.missing_stores] @ extra)

let inventory ?(now = Unix.gettimeofday ()) ~reads_keeper ~base_path () =
  match Ledger.observe_curator ~base_path with
  | Ledger.Missing ->
    let* ledger = load_observed ~load:Ledger.load ~base_path ~ledger_sha256:(Ledger.sha256 Ledger.empty) in
    let absence = "ordinary_absence", ordinary_absence_json ~reads_keeper ~base_path ledger in
    Ok
      (`Assoc
        [ "schema", `String schema
        ; "generated_at", `Float now
        ; "status", `String "missing"
        ; absence
        ])
  | Ledger.Unavailable detail -> Error detail
  | Ledger.Available descriptor ->
    let* ledger = load_observed ~load:Ledger.load ~base_path ~ledger_sha256:descriptor.ledger_sha256 in
    let shown = Ledger.for_reader ~reads_keeper ledger in
    let absence = "ordinary_absence", ordinary_absence_json ~reads_keeper ~base_path shown in
    let dispositions = Ledger.dispositions shown in
    let excluded = List.filter (fun (_, disposition) ->
      match disposition with
      | Ledger.Excluded _ -> true
      | Ledger.Claim_member _ | Ledger.Conflict_member _ -> false) dispositions in
    Ok
      (`Assoc
        [ "schema", `String schema
        ; "generated_at", `Float now
        ; "status", `String "available"
        ; "semantic_verification", `String "not_performed"
        ; "ledger_sha256", `String (Ledger.sha256 shown)
        ; "claim_count", `Int (List.length (Ledger.claims shown))
        ; "conflict_count", `Int (List.length (Ledger.conflicts shown))
        ; "excluded_count", `Int (List.length excluded)
        ; "classified_count", `Int (List.length dispositions)
        ; absence
        ])
;;

let search_with_rank ~rank ~reads_keeper ~base_path ~query ~limit =
  let coverage = Workspace_memory_terms.curator query in
  let expression = coverage.expression in
  if String.trim expression = "" then Error "workspace memory query must be nonblank"
  else if limit <= 0 then Error "workspace memory result limit must be positive"
  else
    let* snapshot = summary ~reads_keeper ~base_path in
    let open Yojson.Safe.Util in
    let rows field kind = match snapshot |> member field with
      | `List rows -> List.map (fun row -> kind, row) rows
      | _ -> [] in
    let candidates = rows "claims" "claim" @ rows "conflicts" "conflict" in
    let claim_of (_, row) = row |> member "text" |> to_string in
    let ranked =
      Keeper_memory_search_match.select ~query:expression ~claim_of
        ~rank:(fun () -> rank ~query:expression (List.map claim_of candidates)) candidates
    in
    let complete (_, reason) = match (reason : Keeper_memory_search_match.reason) with
      | Whole_query | All_terms -> true
      | Query_terms | Unfiltered -> false in
    (* A Curator fallback only publishes complete lexical matches. The
       caller must know that missing fragments could not be ranked. *)
    let selected, ranking_unavailable =
      match ranked.coverage with
      | Complete -> ranked.hits, false
      | Index_unavailable -> List.filter complete ranked.hits, true
    in
    let complete_count =
      List.fold_left (fun count hit -> if complete hit then count + 1 else count) 0 selected in
    let matches, terms = List.take limit selected |> List.map (fun (((kind, row) as item), reason) ->
      let terms =
        if complete (item, reason) then Workspace_memory_terms.Omitted
        else Workspace_memory_terms.partial coverage ~text:(claim_of item)
      in
      `Assoc (["kind", `String kind; "id", member "id" row; "text", member "text" row]
              @ Workspace_memory_terms.fields terms), terms) |> List.split in
    let positions = Workspace_memory_terms.positions coverage terms in
    Ok (`Assoc (["status", member "status" snapshot;
      "semantic_verification", `String "not_performed";
      "ledger_sha256", member "ledger_sha256" snapshot;
      "query", `String query; "total_matches", `Int (List.length selected);
      "all_terms_count", `Int complete_count;
      "ranking_unavailable", `Bool ranking_unavailable;
      "query_truncated", `Bool false;
      "truncated", `Bool (List.length selected > List.length matches);
      "matches", `List matches] @ Workspace_memory_terms.position_fields positions
      @ Workspace_memory_terms.search_fields ~query coverage))

let search = search_with_rank ~rank:Keeper_memory_search_index.rank

module For_testing = struct
  let search_with_rank = search_with_rank
  let summary_with_load = summary_with_load
end

type resolved_snapshot =
  | Missing
  | Resolved of
      { ledger : Ledger.t
      ; ledger_sha256 : string
      ; source_resolution : source_resolution
      ; claim_members : fact_row list String_map.t
      ; conflict_members : fact_row list String_map.t
      }

let resolve_snapshot ~reads_keeper ~base_path =
  let+ view = observe ~base_path in
  match for_reader ~reads_keeper view with
  | Ledger_missing -> Missing
  | Ledger_available { ledger; ledger_sha256; source_resolution; facts } ->
    let grouped kind = index kind ~disposition:(fun row -> row.disposition) facts in
    Resolved { ledger; ledger_sha256; source_resolution
             ; claim_members = grouped Claim; conflict_members = grouped Conflict }
;;

let summary_in_snapshot = function
  | Missing -> Ok (`Assoc ["status", `String "missing"])
  | Resolved { ledger; ledger_sha256; _ } -> Ok (summary_projection ~ledger_sha256 ledger)
;;

let detail_in_snapshot full ~id =
  match full with
  | Missing -> Ok (`Assoc ["found", `Bool false; "status", `String "missing"; "id", `String id])
  | Resolved { ledger; ledger_sha256; source_resolution; claim_members; conflict_members } ->
    let found kind text by_id =
      let member_json row = `Assoc (Ledger.fact_ref_fields row.fact @ observation_fields row) in
      let facts = members by_id id in
      Ok (`Assoc ["found", `Bool true; "id", `String id;
                  "ledger_sha256", `String ledger_sha256;
                  "kind", `String kind; "text", `String text;
                  "semantic_verification", `String "not_performed";
                  "source_resolution", source_resolution_to_json source_resolution;
                  "members", `List (List.map member_json facts)])
    in
    (match Ledger.claim_text ledger id with
     | Some text -> found "claim" text claim_members
     | None ->
       match Ledger.conflict_description ledger id with
       | Some text -> found "conflict" text conflict_members
       | None -> Ok (`Assoc ["found", `Bool false; "id", `String id]))
;;

let detail ~reads_keeper ~base_path ~id =
  let* snapshot = resolve_snapshot ~reads_keeper ~base_path in
  detail_in_snapshot snapshot ~id
