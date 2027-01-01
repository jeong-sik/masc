module Ledger = Workspace_memory_ledger
module Index = Keeper_memory_search_index
module Plan = Workspace_memory_search_plan

type size = Fill_frame | Up_to of int
type search = Selected_only | Planned of Plan.t

type search_depth = { per_query : int; has_more : bool }

type row =
  { fact : Ledger.pending_fact
  ; neighbors : Ledger.pending_fact list
  ; previous_claims : string list
  ; omitted_neighbors : int
  ; search_depth : search_depth option
  ; search_problems : Plan.Problems.t
  }

type ids =
  { claim_ids : (string * string) list
  ; conflict_ids : (string * string) list
  ; selected_ids : (string * Ledger.pending_fact) list
  ; other_sources : int
  }

type batch =
  { rows : row list
  ; selected : Ledger.pending_fact list
  ; input : Yojson.Safe.t
  ; rendered_prompt : string
  ; ids : ids
  ; index_stats : Index.batch_stats
  }

type error =
  | Render_failed of string
  | Index_unavailable of string
  | Invalid_batch of string
  | Measure_failed of string
  | Exceeds_frame of { minimum : batch; bytes : int; frame : int }
  | Invalid_size of int

let error_to_string = function
  | Render_failed detail -> "workspace curator prompt render: " ^ detail
  | Index_unavailable detail -> "workspace curator neighbor index: " ^ detail
  | Invalid_batch detail -> "workspace curator inconsistent request: " ^ detail
  | Measure_failed detail -> "workspace curator request size: " ^ detail
  | Exceeds_frame { bytes; frame; _ } ->
    Printf.sprintf
      "workspace curator: the oldest pending fact alone needs %d request bytes \
       in a %d-byte input frame"
      bytes frame
  | Invalid_size count -> Printf.sprintf "workspace curator batch size must be at least one fact, got %d" count

open Result.Syntax

module Fact_map = Ledger.Fact_map
module String_map = Map.Make (String)

let keeper_id = Ledger.fact_keeper_id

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

let build ~ledger rows =
  let numbering =
    List.fold_left number { order = []; index = Fact_map.empty; count = 0 }
      (List.map (fun row -> row.fact) rows) in
  let numbering =
    List.fold_left (fun numbering row -> List.fold_left number numbering row.neighbors) numbering rows in
  let facts = List.rev numbering.order in
  let shown, claims, conflicts =
    List.fold_left (fun (shown, claims, conflicts) (id, (pending : Ledger.pending_fact)) ->
      let member_of, claims, conflicts =
        match Ledger.disposition ledger pending.fact with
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
  let table field text_of entries =
    Masc_result_list.map (fun (local, id) -> match text_of ledger id with
      | Some text -> Ok (`Assoc ["id", `String local; field, `String text])
      | None -> Error "the captured ledger names an absent claim or conflict")
      (List.rev entries.listed) in
  let* claim_rows = table "claim" Ledger.claim_text claims in
  let* conflict_rows = table "description" Ledger.conflict_description conflicts in
  let* new_facts = Masc_result_list.map (fun row ->
      let* id = local numbering row.fact in
      let* neighbors = Masc_result_list.map (local numbering) row.neighbors in
      let* previous = Masc_result_list.map (fun claim_id -> match String_map.find_opt claim_id claims.by_id with
        | Some local -> Ok local
        | None -> Error "a previous claim is outside the claim table") row.previous_claims in
      Ok ((id, row.fact),
          `Assoc ["id", `String id; "neighbors", `List (List.map (fun id -> `String id) neighbors);
                  "omitted_neighbors", `Int row.omitted_neighbors;
                  "expansion_unavailable", `Bool (not (Plan.Problems.is_empty row.search_problems));
                  "previous_claims", `List (List.map (fun id -> `String id) previous)]))
      rows in
  Ok (`Assoc ["new_facts", `List (List.map snd new_facts); "facts", `List (List.rev shown);
              "claims", `List claim_rows; "conflicts", `List conflict_rows],
      { claim_ids = List.rev claims.listed
      ; conflict_ids = List.rev conflicts.listed
      ; selected_ids = List.map fst new_facts
      ; other_sources = numbering.count - List.length new_facts })

let render_batch ~render ~ledger ~index_stats rows =
  let* input, ids = build ~ledger rows |> Result.map_error (fun detail -> Invalid_batch detail) in
  let* rendered_prompt = render input |> Result.map_error (fun detail -> Render_failed detail) in
  Ok { rows; selected = List.map (fun (row : row) -> row.fact) rows; input; rendered_prompt; ids; index_stats }

(* Retain the ranked prefix. Rebuild the local ids and membership tables
   from what the classifier will actually see, including previous claims. *)
let with_neighbors ~render ~ledger ~index_stats row neighbors =
  let omitted_neighbors = row.omitted_neighbors + List.length row.neighbors - List.length neighbors in
  render_batch ~render ~ledger ~index_stats [ { row with neighbors; omitted_neighbors } ]
;;

let reduce_evidence ~render ~ledger (batch : batch) =
  match batch.rows with
  | [] | _ :: _ :: _ | [ { neighbors = []; _ } ] -> Ok None
  | [ row ] ->
    Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ @@ fun () ->
    let keep, _ = Workspace_memory_narrowing_laws.halves row.neighbors in
    let+ smaller = with_neighbors ~render ~ledger ~index_stats:batch.index_stats row keep in
    Some smaller
;;

let selected_ids batch = batch.ids.selected_ids
let other_sources batch = batch.ids.other_sources
let claim_ids batch = batch.ids.claim_ids
let conflict_ids batch = batch.ids.conflict_ids

let positions facts =
  let add (i, by_id) (f : Ledger.pending_fact) =
    i + 1, Fact_map.add f.fact i by_id
  in
  snd (List.fold_left add (0, Fact_map.empty) facts)
;;

let other_owner (f : Ledger.pending_fact) (g : Ledger.pending_fact) =
  not (String.equal (keeper_id f.fact) (keeper_id g.fact))
;;

let needs_search ~current batch =
  match batch.selected with
  | [] -> false
  | first :: rest ->
    let several_owners = List.exists (other_owner first) rest in
    let shown = positions batch.selected in
    List.exists (fun (f : Ledger.pending_fact) ->
      (several_owners || other_owner first f) && not (Fact_map.mem f.fact shown)) current
;;

let query (fact : Ledger.pending_fact) = keeper_id fact.fact, fact.claim

type matches =
  { earliest : ((int * int) * Ledger.pending_fact) Fact_map.t
  ; more_through : int option
  }

(* BM25 scores across queries are incomparable. Keep the earliest position
   of each source in a round-robin traversal, original first. The index can
   release a probe's hits before executing another, even for broad queries. *)
let remember sources until_selected groups (subject, probe, limit) hits =
  let add current =
    let { earliest; more_through } =
      Option.value current ~default:{ earliest = Fact_map.empty; more_through = None }
    in
    let rec visit seen rank = function
      | [] -> Some { earliest = seen; more_through }
      | (ordinal, _) :: _ when rank = limit ->
        (* Any one extra match proves there is more. Keep only the last
           prefix for which at least one such match remains eligible. *)
        let through = until_selected sources.(ordinal) in
        let last = max through (Option.value more_through ~default:through) in
        Some { earliest = seen; more_through = Some last }
      | (ordinal, _) :: rest ->
        let (source : Ledger.pending_fact) = sources.(ordinal) in
        let position = rank, probe in
        let keep = function
          | Some (earlier, _) as prior when earlier <= position -> prior
          | Some _ | None -> Some (position, source)
        in
        visit (Fact_map.update source.fact keep seen) (rank + 1) rest
    in
    visit earliest 0 hits
  in
  Fact_map.update subject add groups
;;

let retrieve ~search ~rank ~sources ~until_selected fresh =
  match search with
  | Selected_only -> Ok (List.map (fun _ -> [], Plan.Problems.empty, None, max_int) fresh)
  | Planned plan ->
    let job (fact : Ledger.pending_fact) =
      match Fact_map.find_opt fact.fact plan with
      | None -> Error (Invalid_batch "missing search plan for a pending fact")
      | Some (q : Plan.query) ->
        let owner = keeper_id fact.fact in
        let probe position text =
          (fact.fact, position, q.per_query), { Index.owner; text; limit = q.per_query + 1 }
        in
        Ok (fact.fact, q, List.mapi probe (q.original :: q.alternatives))
    in
    let* jobs = Masc_result_list.map job fresh in
    let* groups = rank ~init:Fact_map.empty ~visit:(remember sources until_selected)
        (List.concat_map (fun (_, _, queries) -> queries) jobs)
      |> Result.map_error (fun error -> Index_unavailable (Index.error_to_string error)) in
    let ordered (id, (q : Plan.query), _) =
      match Fact_map.find_opt id groups with
      | None -> Error (Invalid_batch "search missed a subject")
      | Some { earliest; more_through } ->
        let sources =
          Fact_map.bindings earliest |> List.map snd
          |> List.sort (fun (a, _) (b, _) -> Stdlib.compare a b) |> List.map snd
        in
        let depth = { per_query = q.per_query; has_more = Option.is_some more_through } in
        Ok (sources, q.problems, Some depth, Option.value more_through ~default:max_int)
    in
    Masc_result_list.map ordered jobs
;;

(* Within one index, growing a selection can only remove candidates. A
   ranking stays exact until the first retained hit or the last known
   extra match becomes a subject. When
   shrinking past the selection at lookup, a hidden peer might return even
   if the old result was empty. The owner's own sources never qualify. *)
type ranked = { row : row; since : int; through : int }

let rank_prefix ~search ~rank ~sources ~positions ~previous_claims pending cache size =
  let subjects = List.take size pending in
  let reuse (fact : Ledger.pending_fact) =
    match Fact_map.find_opt fact.fact cache with
    | Some hit -> hit.since <= size && size <= hit.through
    | None -> false
  in
  let fresh = List.filter (fun fact -> not (reuse fact)) subjects in
  let until_selected (source : Ledger.pending_fact) =
    Option.value (Fact_map.find_opt source.fact positions) ~default:max_int
  in
  let* rankings = retrieve ~search ~rank:(rank ~selected:size) ~sources ~until_selected fresh in
  let since =
    match search, subjects with
    | Selected_only, _ | Planned _, [] -> 0
    | Planned _, first :: rest ->
      if List.exists (other_owner first) rest then size else 0
  in
  let remember cache (fact : Ledger.pending_fact) (neighbors, search_problems, search_depth, through) =
    let row =
      { fact; neighbors; search_problems; search_depth; omitted_neighbors = 0
      ; previous_claims = Option.value ~default:[] (Fact_map.find_opt fact.fact previous_claims) }
    in
    let through = List.fold_left (fun n source -> min n (until_selected source)) through neighbors in
    Fact_map.add fact.fact { row; since; through } cache
  in
  let cache = List.fold_left2 remember cache fresh rankings in
  let row (f : Ledger.pending_fact) =
    match Fact_map.find_opt f.fact cache with
    | Some hit -> Ok hit.row
    | None -> Error (Invalid_batch "a selected fact was not ranked")
  in
  let+ rows = Masc_result_list.map row subjects in
  cache, rows
;;

(* A probe batch records no ranking work of its own; [prepare] records the
   whole preparation's work on the batch it keeps. *)
let unranked = { Index.index_builds = 0; indexed_rows = 0; queries_executed = 0 }

let prepare ~search ~render ~ledger ~current ~previous_claims ~pending ~size ~frame ~measure =
  Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ @@ fun () ->
  match size, pending with
  | Up_to count, _ when count < 1 -> Error (Invalid_size count)
  | (Fill_frame | Up_to _), [] -> Ok None
  | (Fill_frame | Up_to _), _ :: _ ->
    let inventory = match search with Selected_only -> [] | Planned _ -> current in
    let sources : Ledger.pending_fact array = Array.of_list inventory in
    let total = List.length pending in
    let positions = match search with
      | Selected_only -> Fact_map.empty
      | Planned _ ->
        positions (match size with Fill_frame -> pending | Up_to n -> List.take n pending)
    in
    let subject_position ordinal = Fact_map.find_opt sources.(ordinal).fact positions in
    let fill ~rank =
      (* The oldest [prefix] facts, ranked and rendered, and the bytes the
         caller would send for them. *)
      let attempt ranked prefix =
        let* ranked, rows =
          rank_prefix ~search ~rank ~sources ~positions ~previous_claims pending ranked prefix in
        let* batch = render_batch ~render ~ledger ~index_stats:unranked rows in
        let* bytes = measure batch |> Result.map_error (fun detail -> Measure_failed detail) in
        Ok (ranked, batch, bytes) in
      (* A different prefix can change the eligible neighbors and their
         sizes. Return a measured fit, even if a longer one might also fit. *)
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
      let exceeds minimum bytes = Error (Exceeds_frame { minimum; bytes; frame }) in
      let single_or_exceeds (batch : batch) bytes =
        match batch.rows with
        | [] | _ :: _ :: _ -> Error (Invalid_batch "expected one subject at the frame boundary")
        | [ { neighbors = []; _ } ] -> exceeds batch bytes
        | [ ({ neighbors; _ } as row) ] ->
          let attempt_neighbors count =
            let* batch = with_neighbors ~render ~ledger ~index_stats:unranked row (List.take count neighbors) in
            let* bytes = measure batch |> Result.map_error (fun detail -> Measure_failed detail) in
            Ok (batch, bytes)
          in
          let* batch0, bytes0 = attempt_neighbors 0 in
          if bytes0 > frame then exceeds batch0 bytes0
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
      let unranked_prefix = Fact_map.empty in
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
      Index.with_excluding_owners ~subject_position ~texts:(List.map query inventory) fill in
    (* Every ranking this preparation ran, kept or not, is the batch's work. *)
    let counted batch = { batch with index_stats = stats } in
    match result with
    | Ok batch -> Ok (Option.map counted batch)
    | Error (Exceeds_frame info) ->
      Error (Exceeds_frame { info with minimum = counted info.minimum })
    | Error (Render_failed _ | Index_unavailable _ | Invalid_batch _ | Measure_failed _ | Invalid_size _) as error ->
      error

type step = Plan_search of string | Classify

let next ~plans ~render_search ~render ~ledger ~current ~previous_claims ~pending ~size ~window_tokens =
  Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ @@ fun () ->
  (* A token window guides packing. Exceeding that number of bytes cannot
     establish a token refusal. Give Exact the irreducible request, with all
     omissions already counted. A caller with a byte limit uses [prepare]. *)
  let frame = Option.value ~default:max_int window_tokens in
  let pack ~search ~pending ~measure =
    match prepare ~ledger ~current ~previous_claims ~render ~size ~frame ~search ~pending ~measure with
    | Error (Exceeds_frame { minimum; _ }) -> Ok (Some minimum)
    | (Ok _ | Error (Render_failed _ | Index_unavailable _ | Invalid_batch _ | Measure_failed _ | Invalid_size _)) as result ->
      result
  in
  let known (fact : Ledger.pending_fact) = Fact_map.mem fact.fact plans in
  let bytes batch = String.length batch.rendered_prompt in
  let classify plan pending =
    let+ batch = pack ~search:(Planned plan) ~pending ~measure:(fun b -> Ok (bytes b)) in
    Option.map (fun b -> b, Classify) batch
  in
  match List.take_while known pending with
  | _ :: _ as planned ->
    (* A smaller classification may leave some subjects for the next ask.
       Never pay for a second plan or search with a different row's words. *)
    classify plans planned
  | [] ->
    let pending =
      if Fact_map.is_empty plans then pending
      else List.take_while (fun f -> not (known f)) pending
    in
    let* batch =
      pack ~search:Selected_only ~pending ~measure:(fun b -> Ok (bytes b))
    in
    match batch with
    | None -> Ok None
    | Some batch when not (needs_search ~current batch) -> Ok (Some (batch, Classify))
    | Some batch ->
      let search_prompt batch = render_search (Plan.input (selected_ids batch)) in
      let originals () =
        classify (Plan.originals ~because:(Plan.Template_unavailable, []) batch.selected) batch.selected
      in
      match search_prompt batch with
      | Error _ -> originals ()
      | Ok prompt when String.length prompt <= frame || List.compare_length_with batch.selected 1 = 0 ->
        Ok (Some (batch, Plan_search prompt))
      | Ok _ ->
        (* An operator may have supplied a longer search template. Only in
           this case does the subject list need a second frame measurement. *)
        let measure b =
          let+ text = search_prompt b in
          max (bytes b) (String.length text)
        in
        match pack ~search:Selected_only ~pending:batch.selected ~measure with
        | Error (Measure_failed _) -> originals ()
        | Error (Render_failed _ | Index_unavailable _ | Invalid_batch _ | Exceeds_frame _ | Invalid_size _) as error ->
          error
        | Ok None -> Ok None
        | Ok (Some subset) ->
          match search_prompt subset with
          | Error _ -> originals ()
          | Ok prompt -> Ok (Some (subset, Plan_search prompt))
