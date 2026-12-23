module Ledger = Workspace_memory_ledger
module Index = Keeper_memory_search_index

type error =
  | Invalid_limit
  | Render_failed of string
  | Index_unavailable of string
  | Invalid_batch of string
  | Measure_failed of string
  | Exceeds_frame of { fact : Ledger.fact_ref; bytes : int; frame : int }
  | Invalid_size of int

type size = Fill_frame | Up_to of int

type row =
  { fact : Ledger.pending_fact
  ; neighbors : Ledger.pending_fact list
  ; previous_claims : string list
  }

type ids =
  { claim_ids : (string * string) list
  ; conflict_ids : (string * string) list
  ; selected_ids : (string * Ledger.pending_fact) list
  }

type batch =
  { rows : row list
  ; selected : Ledger.pending_fact list
  ; input : Yojson.Safe.t
  ; rendered_prompt : string
  ; ids : ids
  ; index_stats : Index.batch_stats
  }

let error_to_string = function
  | Invalid_limit -> "workspace curator neighbor limit must be nonnegative"
  | Render_failed detail -> "workspace curator prompt render: " ^ detail
  | Index_unavailable detail -> "workspace curator neighbor index: " ^ detail
  | Invalid_batch detail -> "workspace curator inconsistent request: " ^ detail
  | Measure_failed detail -> "workspace curator request size: " ^ detail
  | Exceeds_frame { fact; bytes; frame } ->
    Printf.sprintf
      "workspace curator: the oldest pending fact %s with its neighbors needs %d request bytes; \
       the receiving Add-on declares a %d-byte frame"
      (Yojson.Safe.to_string (Ledger.fact_ref_to_json fact)) bytes frame
  | Invalid_size count -> Printf.sprintf "workspace curator batch size must be at least one fact, got %d" count

open Result.Syntax

module Fact_map = Ledger.Fact_map
module String_map = Map.Make (String)

let keeper_id = function
  | Ledger.Ordinary { keeper_id; _ } | Ledger.Source_bound { keeper_id; _ } -> keeper_id

let path_json = function
  | Ledger.Ordinary _ -> `Null
  | Ledger.Source_bound { path; _ } -> `String path

(* A local id names one fact, claim or conflict inside one request. Facts are
   numbered by first appearance: every selected fact in row order, then each
   neighbor the first time a row names it. The model reads each text once and
   the host keeps the map back to ledger identities. *)
type numbering =
  { order : (string * Ledger.pending_fact) list; index : string Fact_map.t; count : int }

let number numbering (pending : Ledger.pending_fact) =
  match Fact_map.find_opt pending.fact numbering.index with
  | Some _ -> numbering
  | None ->
    let count = numbering.count + 1 in
    let id = "f" ^ string_of_int count in
    { order = (id, pending) :: numbering.order; index = Fact_map.add pending.fact id numbering.index; count }

let local numbering (pending : Ledger.pending_fact) =
  match Fact_map.find_opt pending.fact numbering.index with
  | Some id -> Ok id
  | None -> Error "a request row names a fact outside its numbering"

type entries = { listed : (string * string) list; by_id : string String_map.t; count : int }

let no_entries = { listed = []; by_id = String_map.empty; count = 0 }

let entry prefix entries id =
  match String_map.find_opt id entries.by_id with
  | Some local -> local, entries
  | None ->
    let count = entries.count + 1 in
    let local = prefix ^ string_of_int count in
    local, { listed = (local, id) :: entries.listed; by_id = String_map.add id local entries.by_id; count }

let texts pairs =
  List.fold_left (fun map (id, text) -> String_map.add id text map) String_map.empty pairs

let build ~ledger rows =
  let dispositions =
    List.fold_left (fun map (fact, disposition) -> Fact_map.add fact disposition map)
      Fact_map.empty (Ledger.dispositions ledger) in
  let numbering =
    List.fold_left number { order = []; index = Fact_map.empty; count = 0 }
      (List.map (fun row -> row.fact) rows) in
  let numbering =
    List.fold_left (fun numbering row -> List.fold_left number numbering row.neighbors) numbering rows in
  let facts = List.rev numbering.order in
  let shown, claims, conflicts =
    List.fold_left (fun (shown, claims, conflicts) (id, (pending : Ledger.pending_fact)) ->
      let member_of, claims, conflicts =
        match Fact_map.find_opt pending.fact dispositions with
        | Some (Ledger.Claim_member claim_id) ->
          let local, claims = entry "c" claims claim_id in `String local, claims, conflicts
        | Some (Ledger.Conflict_member conflict_id) ->
          let local, conflicts = entry "x" conflicts conflict_id in `String local, claims, conflicts
        | Some (Ledger.Excluded _) | None -> `Null, claims, conflicts in
      `Assoc ["id", `String id; "keeper", `String (keeper_id pending.fact);
              "path", path_json pending.fact; "claim", `String pending.claim;
              "member_of", member_of] :: shown, claims, conflicts)
      ([], no_entries, no_entries) facts in
  (* The claims an earlier version of a selected fact supported join the
     claim table, so the model can join one when the fact restates it. *)
  let claims =
    List.fold_left (fun claims row ->
      List.fold_left (fun claims claim_id -> snd (entry "c" claims claim_id)) claims row.previous_claims)
      claims rows in
  let table field known entries =
    Masc_result_list.map (fun (local, id) -> match String_map.find_opt id known with
      | Some text -> Ok (`Assoc ["id", `String local; field, `String text])
      | None -> Error "the captured ledger names an absent claim or conflict")
      (List.rev entries.listed) in
  let* claim_rows = table "claim" (texts (Ledger.claims ledger)) claims in
  let* conflict_rows = table "description" (texts (Ledger.conflicts ledger)) conflicts in
  let* new_facts = Masc_result_list.map (fun row ->
      let* id = local numbering row.fact in
      let* neighbors = Masc_result_list.map (local numbering) row.neighbors in
      let* previous = Masc_result_list.map (fun claim_id -> match String_map.find_opt claim_id claims.by_id with
        | Some local -> Ok local
        | None -> Error "a previous claim is outside the claim table") row.previous_claims in
      Ok ((id, row.fact),
          `Assoc ["id", `String id; "neighbors", `List (List.map (fun id -> `String id) neighbors);
                  "previous_claims", `List (List.map (fun id -> `String id) previous)]))
      rows in
  Ok (`Assoc ["new_facts", `List (List.map snd new_facts); "facts", `List (List.rev shown);
              "claims", `List claim_rows; "conflicts", `List conflict_rows],
      { claim_ids = List.rev claims.listed
      ; conflict_ids = List.rev conflicts.listed
      ; selected_ids = List.map fst new_facts })

let render_batch ~render ~ledger ~index_stats rows =
  let* input, ids = build ~ledger rows |> Result.map_error (fun detail -> Invalid_batch detail) in
  let* rendered_prompt = render input |> Result.map_error (fun detail -> Render_failed detail) in
  Ok { rows; selected = List.map (fun (row : row) -> row.fact) rows; input; rendered_prompt; ids; index_stats }

let selected_ids batch = batch.ids.selected_ids
let claim_ids batch = batch.ids.claim_ids
let conflict_ids batch = batch.ids.conflict_ids

(* Rows ranked so far, newest first, for the first [count] pending facts. *)
type ranked = { rows_rev : row list; count : int }

let query (fact : Ledger.pending_fact) = keeper_id fact.fact, fact.claim

(* Rank only the pending facts not ranked yet, below [size]. *)
let rank_through ~rank ~sources ~previous_claims pending ranked size =
  if size <= ranked.count then Ok ranked
  else
    let fresh = List.filteri (fun index _ -> index >= ranked.count && index < size) pending in
    let* rankings = rank (List.map query fresh)
      |> Result.map_error (fun error -> Index_unavailable (Index.error_to_string error)) in
    let rows = List.map2 (fun (fact : Ledger.pending_fact) hits ->
      { fact
      ; neighbors = List.map (fun (ordinal, _) -> sources.(ordinal)) hits
      ; previous_claims = Option.value ~default:[] (Ledger.Fact_map.find_opt fact.fact previous_claims) })
      fresh rankings in
    Ok { rows_rev = List.rev_append rows ranked.rows_rev; count = size }

(* A probe batch records no ranking work of its own; [prepare] records the
   whole preparation's work on the batch it keeps. *)
let unranked = { Index.index_builds = 0; indexed_rows = 0; queries_executed = 0 }

let prepare ~neighbor_limit ~render ~ledger ~current ~previous_claims ~pending ~size ~frame ~measure =
  Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ @@ fun () ->
  if neighbor_limit < 0 then Error Invalid_limit
  else match size, pending with
  | Up_to count, _ when count < 1 -> Error (Invalid_size count)
  | (Fill_frame | Up_to _), [] -> Ok None
  | (Fill_frame | Up_to _), (oldest : Ledger.pending_fact) :: _ ->
    let sources = Array.of_list current and total = List.length pending in
    let search ~rank =
      (* The oldest [prefix] facts, ranked and rendered, and the bytes the
         caller would send for them. *)
      let attempt ranked prefix =
        let* ranked = rank_through ~rank ~sources ~previous_claims pending ranked prefix in
        let rows = List.take prefix (List.rev ranked.rows_rev) in
        let* batch = render_batch ~render ~ledger ~index_stats:unranked rows in
        let* bytes = measure batch |> Result.map_error (fun detail -> Measure_failed detail) in
        Ok (ranked, batch, bytes) in
      (* Bytes nearly always grow with the prefix, so doubling then bisecting
         finds a large prefix that fits. They can shrink a little when a fact
         many rows name as a neighbor joins the selection and its local id gets
         shorter, so a slightly longer prefix may also fit. Only a measured
         size is ever returned. [fits] is the largest size known to fit, with
         its batch; [over] the smallest size known not to. *)
      let rec search_between ranked (fits, batch) over =
        if over - fits <= 1 then Ok (Some batch)
        else
          let middle = fits + ((over - fits) / 2) in
          let* ranked, candidate, bytes = attempt ranked middle in
          if bytes <= frame then search_between ranked (middle, candidate) over
          else search_between ranked (fits, batch) middle in
      let rec grow ranked (fits, batch) =
        if fits = total then Ok (Some batch)
        else
          let next = min total (2 * fits) in
          let* ranked, candidate, bytes = attempt ranked next in
          if bytes <= frame then grow ranked (next, candidate)
          else search_between ranked (fits, batch) next in
      let exceeds bytes = Error (Exceeds_frame { fact = oldest.fact; bytes; frame }) in
      let shrink_single_row_neighbors (row : row) ~full_bytes =
        match row.neighbors with
        | [] -> exceeds full_bytes
        | neighbors ->
          let attempt_neighbors count =
            let trimmed = { row with neighbors = List.take count neighbors } in
            let* batch = render_batch ~render ~ledger ~index_stats:unranked [ trimmed ] in
            let* bytes = measure batch |> Result.map_error (fun detail -> Measure_failed detail) in
            Ok (batch, bytes)
          in
          let* batch0, bytes0 = attempt_neighbors 0 in
          if bytes0 > frame then exceeds bytes0
          else
            let rec search_neighbors (fits, batch) over =
              if over - fits <= 1 then Ok (Some batch)
              else
                let middle = fits + ((over - fits) / 2) in
                let* candidate, bytes = attempt_neighbors middle in
                if bytes <= frame then search_neighbors (middle, candidate) over
                else search_neighbors (fits, batch) middle
            in
            search_neighbors (0, batch0) (List.length neighbors)
      in
      let single_or_exceeds (batch : batch) bytes =
        match batch.rows with
        | [ row ] -> shrink_single_row_neighbors row ~full_bytes:bytes
        | [] | _ :: _ :: _ -> exceeds bytes
      in
      let unranked_prefix = { rows_rev = []; count = 0 } in
      match size with
      | Fill_frame ->
        let* ranked, batch, bytes = attempt unranked_prefix 1 in
        if bytes <= frame then grow ranked (1, batch) else single_or_exceeds batch bytes
      | Up_to count ->
        (* An earlier answer supports [count] facts: rank exactly that many,
           and look below it only when the frame no longer holds them. *)
        let target = min total count in
        let* ranked, batch, bytes = attempt unranked_prefix target in
        if bytes <= frame then Ok (Some batch)
        else if target = 1 then single_or_exceeds batch bytes
        else
          let* ranked, single, single_bytes = attempt ranked 1 in
          if single_bytes <= frame then search_between ranked (1, single) target
          else single_or_exceeds single single_bytes in
    let result, stats =
      Index.with_excluding_owners ~texts:(List.map query current) ~max_results:neighbor_limit search in
    (* Every ranking this preparation ran, kept or not, is the batch's work. *)
    Result.map (Option.map (fun batch -> { batch with index_stats = stats })) result

