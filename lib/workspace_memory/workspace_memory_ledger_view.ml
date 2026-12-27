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

let observe ~base_path =
  match Ledger.observe_curator ~base_path with
  | Ledger.Missing -> Ok Ledger_missing
  | Ledger.Unavailable detail -> Error detail
  | Ledger.Available descriptor ->
    let* ledger = load_observed ~load:Ledger.load ~base_path
        ~ledger_sha256:descriptor.ledger_sha256 in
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
    Ok (Ledger_available
      { ledger_sha256 = descriptor.ledger_sha256
      ; source_resolution = (match current with
          | Ok _ -> Sources_resolved
          | Error detail -> Sources_unavailable detail)
      ; ledger
      ; facts })

let for_reader ~reads_keeper = function
  | Ledger_missing -> Ledger_missing
  | Ledger_available { ledger_sha256 = _; source_resolution; ledger; facts } ->
    let ledger = Ledger.for_reader ~reads_keeper ledger in
    let facts =
      List.filter (fun row -> Option.is_some (Ledger.disposition ledger row.fact)) facts in
    Ledger_available { ledger_sha256 = Ledger.sha256 ledger; source_resolution; ledger; facts }

let summary_projection ~ledger_sha256 ledger =
  let dispositions = Ledger.dispositions ledger in
  let claim_members, conflict_members =
    List.fold_left (fun (claims, conflicts) (fact, disposition) ->
      match disposition with
      | Ledger.Claim_member id -> String_map.add_to_list id fact claims, conflicts
      | Ledger.Conflict_member id -> claims, String_map.add_to_list id fact conflicts
      | Ledger.Excluded _ -> claims, conflicts)
      (String_map.empty, String_map.empty) dispositions in
  let rows members = List.map (fun (id, text) ->
    let facts = Option.value (String_map.find_opt id members) ~default:[] in
    `Assoc ["id", `String id; "text", `String text;
            "members", `List (List.rev_map Ledger.fact_ref_to_json facts)]) in
  `Assoc ["status", `String "available";
          "semantic_verification", `String "not_performed";
          "ledger_sha256", `String ledger_sha256;
          "claims", `List (rows claim_members (Ledger.claims ledger));
          "conflicts", `List (rows conflict_members (Ledger.conflicts ledger));
          "classified_count", `Int (List.length dispositions)]

let missing_summary = `Assoc ["status", `String "missing"]

(* The ledger as one reader is shown it, without looking for its sources.
   [None] when there is no ledger file. *)
let shown_ledger ~load ~reads_keeper ~base_path =
  match Ledger.observe_curator ~base_path with
  | Ledger.Missing -> Ok None
  | Ledger.Unavailable detail -> Error detail
  | Ledger.Available descriptor ->
    let+ ledger = load_observed ~load ~base_path
        ~ledger_sha256:descriptor.ledger_sha256 in
    Some (Ledger.for_reader ~reads_keeper ledger)

let summary_with_load ~load ~reads_keeper ~base_path =
  let+ shown = shown_ledger ~load ~reads_keeper ~base_path in
  match shown with
  | None -> missing_summary
  | Some ledger -> summary_projection ~ledger_sha256:(Ledger.sha256 ledger) ledger

let summary ~reads_keeper ~base_path =
  summary_with_load ~load:Ledger.load ~reads_keeper ~base_path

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

let ranking_failure_logged = Atomic.make false

let search_with_rank ~rank ~reads_keeper ~base_path ~query ~limit =
  if String.trim query = "" then Error "workspace memory query must be nonblank"
  else if limit <= 0 then Error "workspace memory result limit must be positive"
  else
    let* shown = shown_ledger ~load:Ledger.load ~reads_keeper ~base_path in
    let candidates = match shown with
      | None -> []
      | Some ledger ->
        List.map (fun entry -> "claim", entry) (Ledger.claims ledger)
        @ List.map (fun entry -> "conflict", entry) (Ledger.conflicts ledger) in
    let texts = List.map (fun (_, (_, text)) -> text) candidates in
    let ranked = match rank ~query texts with
      | Ok ranked -> ranked
      | Error error ->
        if Atomic.compare_and_set ranking_failure_logged false true then
          Log.Keeper.warn
            "workspace memory search answers in store order; the ranking index failed \
             (logged once per process): %s"
            (Keeper_memory_search_index.error_to_string error);
        [] in
    (* As in personal memory search, literal matches cover short Korean words
       and short ASCII terms that FTS5's trigram tokenizer cannot index. *)
    let literal = List.mapi (fun ordinal text -> ordinal, text) texts
      |> List.filter_map (fun (ordinal, text) ->
           if String_util.contains_query_term_ci text query then Some ordinal else None) in
    let fragments = List.map fst ranked in
    let remaining = List.mapi (fun ordinal text -> ordinal, text) texts
      |> List.filter_map (fun (ordinal, text) ->
           if String_util.contains_all_query_terms_ci text query then Some ordinal else None) in
    let taken = Array.make (List.length candidates) false in
    let selected = List.fold_left (fun ordered ordinal ->
      if taken.(ordinal) then ordered else (taken.(ordinal) <- true; ordinal :: ordered))
      [] (literal @ fragments @ remaining) |> List.rev in
    let candidates = Array.of_list candidates in
    let matches = List.take limit selected |> List.map (fun ordinal ->
      let kind, (id, text) = candidates.(ordinal) in
      `Assoc ["kind", `String kind; "id", `String id; "text", `String text]) in
    let status, ledger_sha256 = match shown with
      | None -> "missing", `Null
      | Some ledger -> "available", `String (Ledger.sha256 ledger) in
    Ok (`Assoc ["status", `String status;
      "semantic_verification", `String "not_performed";
      "ledger_sha256", ledger_sha256;
      "query", `String query; "total_matches", `Int (List.length selected);
      "matches", `List matches])

let search = search_with_rank ~rank:Keeper_memory_search_index.rank

module For_testing = struct
  let search_with_rank = search_with_rank
  let summary_with_load = summary_with_load
end

type resolved_snapshot = view

let resolve_snapshot ~reads_keeper ~base_path =
  Result.map (for_reader ~reads_keeper) (observe ~base_path)

let summary_in_snapshot = function
  | Ledger_missing -> missing_summary
  | Ledger_available { ledger_sha256; ledger; _ } -> summary_projection ~ledger_sha256 ledger

let member_json { fact; current_claim; source_state; _ } =
  `Assoc (Ledger.fact_ref_fields fact @
    ["current_claim", (match current_claim with
       | None -> `Null | Some claim -> `String claim);
     "source_state", `String (source_state_to_string source_state)])

let detail_in_snapshot snapshot ~id =
  match snapshot with
  | Ledger_missing -> `Assoc ["found", `Bool false; "status", `String "missing"; "id", `String id]
  | Ledger_available { ledger_sha256; source_resolution; ledger; facts } ->
    let found ~kind text disposition =
      let members = List.filter (fun row -> row.disposition = disposition) facts in
      `Assoc ["found", `Bool true; "id", `String id;
              "ledger_sha256", `String ledger_sha256;
              "kind", `String kind; "text", `String text;
              "semantic_verification", `String "not_performed";
              "source_resolution", (match source_resolution with
                | Sources_resolved -> `Assoc ["status", `String "available"]
                | Sources_unavailable detail ->
                  `Assoc ["status", `String "unavailable"; "detail", `String detail]);
              "members", `List (List.map member_json members)] in
    (match Ledger.claim_text ledger id, Ledger.conflict_description ledger id with
     | Some claim, _ -> found ~kind:"claim" claim (Ledger.Claim_member id)
     | None, Some description -> found ~kind:"conflict" description (Ledger.Conflict_member id)
     | None, None -> `Assoc ["found", `Bool false; "id", `String id])

let detail ~reads_keeper ~base_path ~id =
  let+ snapshot = resolve_snapshot ~reads_keeper ~base_path in
  detail_in_snapshot snapshot ~id
