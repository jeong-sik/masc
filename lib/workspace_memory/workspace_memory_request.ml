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
  { fact_ids : (string * Ledger.fact_ref) list
  ; claim_ids : (string * string) list
  ; conflict_ids : (string * string) list
  ; selected_ids : (string * Ledger.pending_fact) list
  }

type batch =
  { rows : row list
  ; selected : Ledger.pending_fact list
  ; size : size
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

let claim_sha256 = function
  | Ledger.Ordinary { claim_sha256; _ } | Ledger.Source_bound { claim_sha256; _ } -> claim_sha256

let rec traverse f = function
  | [] -> Ok []
  | x :: xs ->
    let* y = f x in
    let* ys = traverse f xs in
    Ok (y :: ys)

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
    traverse (fun (local, id) -> match String_map.find_opt id known with
      | Some text -> Ok (`Assoc ["id", `String local; field, `String text])
      | None -> Error "the captured ledger names an absent claim or conflict")
      (List.rev entries.listed) in
  let* claim_rows = table "claim" (texts (Ledger.claims ledger)) claims in
  let* conflict_rows = table "description" (texts (Ledger.conflicts ledger)) conflicts in
  let* new_facts = traverse (fun row ->
      let* id = local numbering row.fact in
      let* neighbors = traverse (local numbering) row.neighbors in
      let* previous = traverse (fun claim_id -> match String_map.find_opt claim_id claims.by_id with
        | Some local -> Ok local
        | None -> Error "a previous claim is outside the claim table") row.previous_claims in
      Ok ((id, row.fact),
          `Assoc ["id", `String id; "neighbors", `List (List.map (fun id -> `String id) neighbors);
                  "previous_claims", `List (List.map (fun id -> `String id) previous)]))
      rows in
  Ok (`Assoc ["new_facts", `List (List.map snd new_facts); "facts", `List (List.rev shown);
              "claims", `List claim_rows; "conflicts", `List conflict_rows],
      { fact_ids = List.map (fun (id, (pending : Ledger.pending_fact)) -> id, pending.fact) facts
      ; claim_ids = List.rev claims.listed
      ; conflict_ids = List.rev conflicts.listed
      ; selected_ids = List.map fst new_facts })

let check_rows rows =
  let rec selected seen = function
    | [] -> Ok ()
    | (row : row) :: rest ->
      if Fact_map.mem row.fact.fact seen then Error "a request selects one fact twice"
      else selected (Fact_map.add row.fact.fact () seen) rest in
  let neighbors (row : row) =
    let owner = keeper_id row.fact.fact in
    let rec loop seen = function
      | [] -> Ok ()
      | (neighbor : Ledger.pending_fact) :: rest ->
        if String.equal (keeper_id neighbor.fact) owner
        then Error "a neighbor belongs to the selected fact's Keeper"
        else if Fact_map.mem neighbor.fact seen then Error "a row repeats a neighbor"
        else loop (Fact_map.add neighbor.fact () seen) rest in
    loop Fact_map.empty row.neighbors in
  let* () = selected Fact_map.empty rows in
  let* _ = traverse neighbors rows in
  Ok ()

(* The model reads the input as [build] lays it out. A restore builds it again
   from the snapshot rows and the captured ledger, so it renders the same prompt. *)
let rendered ~render ~size ~index_stats rows input ids =
  let* rendered_prompt = render input |> Result.map_error (fun detail -> Render_failed detail) in
  Ok { rows; selected = List.map (fun (row : row) -> row.fact) rows; size; input; rendered_prompt; ids; index_stats }

let render_batch ~render ~ledger ~size ~index_stats rows =
  let* input, ids = build ~ledger rows |> Result.map_error (fun detail -> Invalid_batch detail) in
  rendered ~render ~size ~index_stats rows input ids

let selected_ids batch = batch.ids.selected_ids
let claim_ids batch = batch.ids.claim_ids
let conflict_ids batch = batch.ids.conflict_ids

let batch_schema = "workspace.memory.classification-batch.v5"

(* [null] is [Fill_frame]: no count bound, the frame decides. *)
let size_to_json = function
  | Fill_frame -> `Null
  | Up_to count -> `Int count
let size_of_json = function
  | `Null -> Ok Fill_frame
  | `Int count when count >= 1 -> Ok (Up_to count)
  | _ -> Error "up_to must be null or a positive fact count"

let batch_to_json (batch : batch) =
  let stats = batch.index_stats in
  let pairs field values =
    `List (List.map (fun (local, value) -> `Assoc ["id", `String local; field, value]) values) in
  `Assoc ["schema", `String batch_schema; "up_to", size_to_json batch.size; "input", batch.input;
    "facts", pairs "fact" (List.map (fun (id, fact) -> id, Ledger.fact_ref_to_json fact) batch.ids.fact_ids);
    "claims", pairs "claim_id" (List.map (fun (id, claim) -> id, `String claim) batch.ids.claim_ids);
    "conflicts", pairs "conflict_id"
      (List.map (fun (id, conflict) -> id, `String conflict) batch.ids.conflict_ids);
    "index_stats", `Assoc ["index_builds", `Int stats.index_builds;
      "indexed_rows", `Int stats.indexed_rows; "queries_executed", `Int stats.queries_executed]]

let snapshot_fields names = function
  | `Assoc fields when List.sort String.compare (List.map fst fields) = List.sort String.compare names -> Ok fields
  | _ -> Error "batch snapshot has unknown, missing or repeated fields"
let snapshot_text = function
  | `String value when String.trim value <> "" -> Ok value
  | _ -> Error "batch snapshot expects nonblank text"
let snapshot_array decode = function
  | `List rows -> traverse decode rows
  | _ -> Error "batch snapshot expects an array"
let snapshot_pairs field decode json =
  snapshot_array (fun row ->
    let* fields = snapshot_fields ["id"; field] row in
    let* id = snapshot_text (List.assoc "id" fields) in
    let* value = decode (List.assoc field fields) in
    Ok (id, value)) json

let batch_of_json ~ledger ~render json =
  let decode () =
    let* fields = snapshot_fields
        ["schema"; "up_to"; "input"; "facts"; "claims"; "conflicts"; "index_stats"] json in
    let* schema = snapshot_text (List.assoc "schema" fields) in
    let* () = if String.equal schema batch_schema then Ok () else Error "unknown classification batch schema" in
    let* size = size_of_json (List.assoc "up_to" fields) in
    let* fact_ids = snapshot_pairs "fact" Ledger.fact_ref_of_json (List.assoc "facts" fields) in
    let* claim_ids = snapshot_pairs "claim_id" snapshot_text (List.assoc "claims" fields) in
    let* conflict_ids = snapshot_pairs "conflict_id" snapshot_text (List.assoc "conflicts" fields) in
    let input = List.assoc "input" fields in
    let* input_fields = snapshot_fields ["new_facts"; "facts"; "claims"; "conflicts"] input in
    let* shown = snapshot_array (fun row ->
        let* fields = snapshot_fields ["id"; "keeper"; "path"; "claim"; "member_of"] row in
        let* id = snapshot_text (List.assoc "id" fields) in
        let* claim = snapshot_text (List.assoc "claim" fields) in
        Ok (id, claim)) (List.assoc "facts" input_fields) in
    let refs = texts fact_ids and claims = texts shown in
    let pending id =
      match String_map.find_opt id refs, String_map.find_opt id claims with
      | Some fact, Some claim ->
        if String.equal (claim_sha256 fact) Agent_core_sha256.(digest_string claim |> to_hex)
        then Ok { Ledger.fact; claim } else Error "snapshot claim does not match its source hash"
      | None, (None | Some _) | Some _, None -> Error "snapshot names a fact outside its id map" in
    let claim_of_local = texts claim_ids in
    let* rows = snapshot_array (fun row ->
        let* fields = snapshot_fields ["id"; "neighbors"; "previous_claims"] row in
        let* fact = let* id = snapshot_text (List.assoc "id" fields) in pending id in
        let* neighbors = snapshot_array (fun neighbor -> let* id = snapshot_text neighbor in pending id)
            (List.assoc "neighbors" fields) in
        let* previous_claims = snapshot_array (fun local ->
            let* local = snapshot_text local in
            match String_map.find_opt local claim_of_local with
            | Some claim_id -> Ok claim_id
            | None -> Error "snapshot names a previous claim outside its id map")
            (List.assoc "previous_claims" fields) in
        Ok { fact; neighbors; previous_claims }) (List.assoc "new_facts" input_fields) in
    let* () = if rows = [] then Error "classification batch has no selected facts" else check_rows rows in
    let* () = match size with
      | Up_to count when List.length rows > count -> Error "snapshot selects more facts than its up_to"
      | Up_to _ | Fill_frame -> Ok () in
    let disposed =
      List.fold_left (fun map (fact, _) -> Fact_map.add fact () map) Fact_map.empty (Ledger.dispositions ledger) in
    let* () = if List.exists (fun (row : row) -> Fact_map.mem row.fact.fact disposed) rows
      then Error "snapshot selected fact already has a captured ledger disposition" else Ok () in
    (* The captured ledger decides every membership and entry text the model
       saw. Rebuilding from the rows and that ledger and requiring equality
       binds the request to the before-state its commit changes. *)
    let* expected, ids = build ~ledger rows in
    let* () = if Yojson.Safe.equal expected input && ids.fact_ids = fact_ids
                 && ids.claim_ids = claim_ids && ids.conflict_ids = conflict_ids then Ok ()
      else Error "snapshot differs from its selected facts or captured ledger context" in
    let* stats = snapshot_fields ["index_builds"; "indexed_rows"; "queries_executed"] (List.assoc "index_stats" fields) in
    let count key = match List.assoc key stats with
      | `Int count when count >= 0 -> Ok count
      | _ -> Error "snapshot index statistics must be nonnegative integers" in
    let* index_builds = count "index_builds" in
    let* indexed_rows = count "indexed_rows" in
    let* queries_executed = count "queries_executed" in
    Ok (rows, size, expected, ids, { Index.index_builds; indexed_rows; queries_executed }) in
  let* rows, size, input, ids, index_stats = decode () |> Result.map_error (fun detail -> Invalid_batch detail) in
  rendered ~render ~size ~index_stats rows input ids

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
        let* batch = render_batch ~render ~ledger ~size ~index_stats:unranked rows in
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
            let* batch = render_batch ~render ~ledger ~size ~index_stats:unranked [ trimmed ] in
            let* bytes = measure batch |> Result.map_error (fun detail -> Measure_failed detail) in
            Ok (batch, bytes)
          in
          let* batch0, bytes0 = attempt_neighbors 0 in
          if bytes0 > frame then exceeds full_bytes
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

let narrow ~render ~ledger batch =
  match batch.rows with
  | [] | [_] -> Ok None
  | _ :: _ :: _ ->
    (* Finite whole-row bisection follows an actual provider refusal. It reads
       only the parent rows and the parent's captured ledger, so one parent
       always yields the same child. This is not a byte/token estimate and
       never trims a row's neighbors. *)
    let rows = List.take (List.length batch.rows / 2) batch.rows in
    let* child = render_batch ~render ~ledger ~size:batch.size ~index_stats:batch.index_stats rows in
    Ok (Some child)
