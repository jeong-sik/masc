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
  { disposition : Ledger.disposition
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
        { disposition; current_claim = observed; source_state })
        (Ledger.dispositions ledger) in
    Ok (Ledger_available
      { ledger_sha256 = descriptor.ledger_sha256
      ; source_resolution = (match current with
          | Ok _ -> Sources_resolved
          | Error detail -> Sources_unavailable detail)
      ; ledger
      ; facts })

let view_to_json = function
  | Ledger_missing -> `Assoc ["status", `String "missing"]
  | Ledger_available { ledger_sha256; source_resolution; ledger; facts } ->
    let ledger_json = Ledger.to_json ledger in
    let fact_jsons =
      ledger_json |> Yojson.Safe.Util.member "facts" |> Yojson.Safe.Util.to_list in
    let enriched = List.map2 (fun row json ->
      match json with
      | `Assoc fields -> `Assoc (fields @
          ["current_claim", (match row.current_claim with
             | None -> `Null | Some claim -> `String claim);
           "source_state", `String (source_state_to_string row.source_state)])
      | _ -> json)
      facts fact_jsons in
    `Assoc
      [ "status", `String "available"
      ; "semantic_verification", `String "not_performed"
      ; "ledger_sha256", `String ledger_sha256
      ; "source_resolution", (match source_resolution with
          | Sources_resolved -> `Assoc ["status", `String "available"]
          | Sources_unavailable detail ->
            `Assoc ["status", `String "unavailable"; "detail", `String detail])
      ; "ledger", (match ledger_json with
          | `Assoc fields -> `Assoc (List.map (fun (key, value) ->
              if key = "facts" then key, `List enriched else key, value) fields)
          | json -> json) ]

let read ~base_path = Result.map view_to_json (observe ~base_path)

let member_refs facts ~kind ~id =
  facts |> List.filter_map (function
    | `Assoc fields ->
      (match List.assoc_opt "disposition" fields with
       | Some (`Assoc disposition) when List.assoc_opt "kind" disposition = Some (`String kind)
         && List.assoc_opt (kind ^ "_id") disposition = Some (`String id) ->
         Some (`Assoc (List.filter (fun (key, _) -> key <> "disposition") fields))
       | _ -> None)
    | _ -> None)

let grouped_member_refs facts =
  List.fold_left (fun (claims, conflicts) -> function
    | `Assoc fields ->
      let reference = `Assoc (List.filter (fun (key, _) ->
        match key with
        | "disposition" | "current_claim" | "source_state" -> false
        | _ -> true) fields) in
      (match List.assoc_opt "disposition" fields with
       | Some (`Assoc disposition) ->
         (match List.assoc_opt "kind" disposition with
          | Some (`String "claim") ->
            (match List.assoc_opt "claim_id" disposition with
             | Some (`String id) ->
               let previous = match String_map.find_opt id claims with
                 | Some members -> members | None -> [] in
               String_map.add id (reference :: previous) claims, conflicts
             | _ -> claims, conflicts)
          | Some (`String "conflict") ->
            (match List.assoc_opt "conflict_id" disposition with
             | Some (`String id) ->
               let previous = match String_map.find_opt id conflicts with
                 | Some members -> members | None -> [] in
               claims, String_map.add id (reference :: previous) conflicts
             | _ -> claims, conflicts)
          | _ -> claims, conflicts)
       | _ -> claims, conflicts)
    | _ -> claims, conflicts)
    (String_map.empty, String_map.empty) facts

let summary_projection ~ledger_sha256 ledger =
  let open Yojson.Safe.Util in
  let facts = ledger |> member "facts" |> to_list in
  let claim_members, conflict_members = grouped_member_refs facts in
  let rows field id_field text_field members =
    ledger |> member field |> to_list |> List.map (fun entry ->
      let id = entry |> member id_field |> to_string in
      let references = Option.value (String_map.find_opt id members) ~default:[] in
      `Assoc ["id", `String id; "text", member text_field entry;
              "members", `List (List.rev references)]) in
  `Assoc ["status", `String "available";
          "semantic_verification", `String "not_performed";
          "ledger_sha256", `String ledger_sha256;
          "claims", `List (rows "claims" "claim_id" "claim" claim_members);
          "conflicts", `List (rows "conflicts" "conflict_id" "description" conflict_members);
          "classified_count", `Int (List.length facts)]

let summary_with_load ~load ~base_path =
  match Ledger.observe_curator ~base_path with
  | Ledger.Missing -> Ok (`Assoc ["status", `String "missing"])
  | Ledger.Unavailable detail -> Error detail
  | Ledger.Available descriptor ->
    let* ledger = load_observed ~load ~base_path
        ~ledger_sha256:descriptor.ledger_sha256 in
    Ok (summary_projection ~ledger_sha256:descriptor.ledger_sha256 (Ledger.to_json ledger))

let summary ~base_path = summary_with_load ~load:Ledger.load ~base_path

let briefing_fields = function
  | Error _ -> ["status", `String "unavailable"]
  | Ok Workspace_memory_briefing.Missing -> ["status", `String "pending"]
  | Ok (Workspace_memory_briefing.Current summary) ->
    ["status", `String "current"; "text", `String summary.text]
  | Ok (Workspace_memory_briefing.Stale summary) ->
    ["status", `String "stale"; "text", `String summary.text]

let schema = "workspace.memory.inventory.v1"

let ordinary_absence_json ~base_path ledger =
  match Context.collect ~base_path with
  | Error detail -> `Assoc ["status", `String "unavailable"; "detail", `String detail]
  | Ok context ->
    let status, (counts : Ledger.ordinary_absence_counts), extra =
      match Ledger.ordinary_absence ledger (Context.keepers context) with
      | Ledger.Complete counts -> "complete", counts, []
      | Ledger.Partial { counts; unavailable_stores } ->
        "partial", counts, ["unavailable_stores", `Int unavailable_stores] in
    `Assoc (["status", `String status; "facts", `Int counts.facts;
             "absent", `Int counts.absent; "available_stores", `Int counts.available_stores;
             "missing_stores", `Int counts.missing_stores] @ extra)

let observation ?(now = Unix.gettimeofday ()) ~include_briefing ~base_path () =
  match Ledger.observe_curator ~base_path with
  | Ledger.Missing ->
    let* absence = if include_briefing then Ok [] else
      let* ledger = load_observed ~load:Ledger.load ~base_path ~ledger_sha256:(Ledger.sha256 Ledger.empty) in
      Ok ["ordinary_absence", ordinary_absence_json ~base_path ledger] in
    Ok
      (`Assoc
        ([ "schema", `String schema
        ; "generated_at", `Float now
        ; "status", `String "missing"
        ] @ absence))
  | Ledger.Unavailable detail -> Error detail
  | Ledger.Available descriptor ->
    let* absence = if include_briefing then Ok [] else
      let* ledger = load_observed ~load:Ledger.load ~base_path ~ledger_sha256:descriptor.ledger_sha256 in
      Ok ["ordinary_absence", ordinary_absence_json ~base_path ledger] in
    let briefing_base = briefing_fields descriptor.briefing in
    let briefing =
      if include_briefing
      then briefing_base
      else
        let filtered = List.filter (fun (key, _) -> key <> "text") briefing_base in
        match descriptor.briefing with
        | Error _ -> filtered
        | Ok _ ->
          let building_json =
            match descriptor.building with
            | Ok (Some (pass : Workspace_memory_briefing.pass)) ->
              `Assoc [ "target", `Int pass.target; "remaining", `Int pass.remaining ]
            | Ok None | Error _ -> `Null
          in
          filtered @ [ "building", building_json ]
    in
    Ok
      (`Assoc
        ([ "schema", `String schema
        ; "generated_at", `Float now
        ; "status", `String "available"
        ; "semantic_verification", `String "not_performed"
        ; "ledger_sha256", `String descriptor.ledger_sha256
        ; "claim_count", `Int descriptor.claim_count
        ; "conflict_count", `Int descriptor.conflict_count
        ; "excluded_count", `Int descriptor.excluded_count
        ; "classified_count", `Int descriptor.classified_count
        ; "briefing", `Assoc briefing
        ] @ absence))
;;

let inventory ?now ~base_path () = observation ?now ~include_briefing:false ~base_path ()
let briefing ?now ~base_path () = observation ?now ~include_briefing:true ~base_path ()

let ranking_failure_logged = Atomic.make false

let search_with_rank ~rank ~base_path ~query ~limit =
  if String.trim query = "" then Error "workspace memory query must be nonblank"
  else if limit <= 0 then Error "workspace memory result limit must be positive"
  else
    let* snapshot = summary ~base_path in
    let open Yojson.Safe.Util in
    let rows field kind = match snapshot |> member field with
      | `List rows -> List.map (fun row -> kind, row) rows
      | _ -> [] in
    let candidates = rows "claims" "claim" @ rows "conflicts" "conflict" in
    let texts = List.map (fun (_, row) -> row |> member "text" |> to_string) candidates in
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
      let kind, row = candidates.(ordinal) in
      `Assoc ["kind", `String kind; "id", member "id" row; "text", member "text" row]) in
    Ok (`Assoc ["status", member "status" snapshot;
      "semantic_verification", `String "not_performed";
      "ledger_sha256", member "ledger_sha256" snapshot;
      "query", `String query; "total_matches", `Int (List.length selected);
      "matches", `List matches])

let search = search_with_rank ~rank:Keeper_memory_search_index.rank

module For_testing = struct
  let search_with_rank = search_with_rank
  let summary_with_load = summary_with_load
end

type resolved_snapshot = Yojson.Safe.t

let resolve_snapshot = read

let summary_in_snapshot full =
  let open Yojson.Safe.Util in
  match member "status" full, member "ledger_sha256" full with
  | `String "missing", _ -> Ok (`Assoc ["status", `String "missing"])
  | `String "available", `String ledger_sha256 ->
    Ok (summary_projection ~ledger_sha256 (member "ledger" full))
  | _ -> Error "workspace ledger view has an invalid shape"

let detail_in_snapshot full ~id =
  match full with
  | `Assoc fields when List.assoc_opt "status" fields = Some (`String "missing") ->
    Ok (`Assoc ["found", `Bool false; "status", `String "missing"; "id", `String id])
  | `Assoc fields ->
    let ledger = List.assoc "ledger" fields in
    let entries kind field text_field =
      let rows = Yojson.Safe.Util.member field ledger |> Yojson.Safe.Util.to_list in
      List.find_map (function
        | `Assoc values when List.assoc_opt (kind ^ "_id") values = Some (`String id) ->
          Option.map (fun text -> kind, text) (match List.assoc_opt text_field values with
            | Some (`String text) -> Some text | _ -> None)
        | _ -> None) rows in
    (match entries "claim" "claims" "claim" with
     | Some row -> Some row
     | None -> entries "conflict" "conflicts" "description")
    |> (function
      | None -> Ok (`Assoc ["found", `Bool false; "id", `String id])
      | Some (kind, text) ->
        let facts = Yojson.Safe.Util.member "facts" ledger |> Yojson.Safe.Util.to_list in
        Ok (`Assoc ["found", `Bool true; "id", `String id;
                    "ledger_sha256", List.assoc "ledger_sha256" fields;
                    "kind", `String kind; "text", `String text;
                    "semantic_verification", `String "not_performed";
                    "source_resolution", List.assoc "source_resolution" fields;
                    "members", `List (member_refs facts ~kind ~id)]))
  | _ -> Error "workspace ledger view has an invalid shape"

let detail ~base_path ~id =
  let* snapshot = resolve_snapshot ~base_path in
  detail_in_snapshot snapshot ~id
