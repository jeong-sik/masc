module StringMap = Map.Make (String)
module StringSet = Set.Make (String)

type preencoded_response = {
  body : string;
  etag : string;
  digest : Digest.t;
}
let response_cache_max_entries = 32
let response_cache_max_total_bytes = 4 * 1024 * 1024
let response_cache_max_entry_bytes = 1024 * 1024
let response_cache_max_vars_bytes = 4096
let response_preencode_inline_max_bytes = 2048

let pure_goal_snapshot_fields : StringSet.t =
  StringSet.of_list
    [
      "__typename";
      "id";
      "goalId";
      "criterionRevision";
      "title";
      "measure";
      "procedure";
      "dueDate";
      "priority";
      "phase";
      "lastReviewNote";
      "lastReviewAt";
      "createdAt";
      "updatedAt";
      (* Constant for a Goal ([Operator_wait_push.pushed Goal_confirmation]).
         It leaves this set if that judgment ever reads state the planning
         stamp does not cover, such as the authorization zone. *)
      "pushedToOperator";
    ]

let pure_planning_leaf_fields : StringSet.t =
  StringSet.of_list
    [
      "__typename";
      "generatedAt";
      "rollup";
      "taskBacklog";
      "reason";
      "field";
      "file";
      "mirror";
      "resetStep";
    ]

let collect_doc_fragments (doc : Graphql_parser.document) :
    Graphql_parser.fragment StringMap.t =
  List.fold_left
    (fun acc def ->
      match def with
      | Graphql_parser.Operation _ -> acc
      | Graphql_parser.Fragment frag -> StringMap.add frag.name frag acc)
    StringMap.empty doc

let rec is_pure_goal_selection_set ~frag_map ~visiting
    (selections : Graphql_parser.selection list) : bool =
  List.for_all
    (function
      | Graphql_parser.Field f -> StringSet.mem f.name pure_goal_snapshot_fields
      | Graphql_parser.InlineFragment inf -> (
          match inf.type_condition with
          | None | Some "Goal" | Some "Node" ->
              is_pure_goal_selection_set ~frag_map ~visiting inf.selection_set
          | Some _ -> false)
      | Graphql_parser.FragmentSpread spread -> (
          if StringSet.mem spread.name visiting then false
          else
            match StringMap.find_opt spread.name frag_map with
            | None -> false
            | Some (frag : Graphql_parser.fragment) -> (
                match frag.type_condition with
                | "Goal" | "Node" ->
                    is_pure_goal_selection_set ~frag_map
                      ~visiting:(StringSet.add spread.name visiting)
                      frag.selection_set
                | _ -> false)))
    selections

let rec is_pure_planning_selection_set ~frag_map ~visiting
    (selections : Graphql_parser.selection list) : bool =
  List.for_all
    (function
      | Graphql_parser.Field f ->
          if String.equal f.name "goals" then
            is_pure_goal_selection_set ~frag_map ~visiting:StringSet.empty
              f.selection_set
          else StringSet.mem f.name pure_planning_leaf_fields
      | Graphql_parser.InlineFragment inf -> (
          match inf.type_condition with
          | None | Some "PlanningResult" | Some "PlanningSnapshot"
          | Some "GoalStoreUnavailable" ->
              is_pure_planning_selection_set ~frag_map ~visiting
                inf.selection_set
          | Some _ -> false)
      | Graphql_parser.FragmentSpread spread -> (
          if StringSet.mem spread.name visiting then false
          else
            match StringMap.find_opt spread.name frag_map with
            | None -> false
            | Some (frag : Graphql_parser.fragment) -> (
                match frag.type_condition with
                | "PlanningResult" | "PlanningSnapshot" | "GoalStoreUnavailable"
                  ->
                    is_pure_planning_selection_set ~frag_map
                      ~visiting:(StringSet.add spread.name visiting)
                      frag.selection_set
                | _ -> false)))
    selections

let is_small_json_within ~budget (json : Yojson.Basic.t) : bool =
  let rec go acc (v : Yojson.Basic.t) =
    if acc > budget then None
    else
      match v with
      | `Null -> Some (acc + 4)
      | `Bool b -> Some (acc + if b then 4 else 5)
      | `Int _ -> Some (acc + 20)
      | `Float _ -> Some (acc + 24)
      | `String s ->
          let slen = String.length s in
          if slen > budget then None
          else
            let n = acc + 2 + (slen * 2) in
            if n > budget then None else Some n
      | `List items -> go_list (acc + 2) items
      | `Assoc fields -> go_assoc (acc + 2) fields
  and go_list acc = function
    | [] -> if acc > budget then None else Some acc
    | item :: rest -> (
        match go acc item with
        | None -> None
        | Some next ->
            let sep = match rest with [] -> 0 | _ :: _ -> 1 in
            go_list (next + sep) rest)
  and go_assoc acc = function
    | [] -> if acc > budget then None else Some acc
    | (k, v) :: rest ->
        let klen = String.length k in
        if klen > budget then None
        else
          let after_key = acc + 3 + (klen * 2) in
          if after_key > budget then None
          else
            match go after_key v with
            | None -> None
            | Some next ->
                let sep = match rest with [] -> 0 | _ :: _ -> 1 in
                go_assoc (next + sep) rest
  in
  match go 0 json with
  | Some n when n <= budget -> true
  | Some _ | None -> false

let preencode_json_response (json : Yojson.Basic.t) : preencoded_response =
  let encode () =
    let body = Yojson.Basic.to_string json in
    let digest = Digest.string body in
    let etag = Http_server_eio.Response.weak_etag_of_digest digest in
    { body; etag; digest }
  in
  if is_small_json_within ~budget:response_preencode_inline_max_bytes json then
    encode ()
  else
    Domain_pool_ref.submit_cpu_or_inline ~name:"Graphql_api.preencode_response"
      encode

let canonical_variables_key
    (variables : (string * Graphql_parser.const_value) list) : string option =
  match variables with
  | [] -> Some ""
  | _ :: _ ->
      let buf = Buffer.create 128 in
      let fits () = Buffer.length buf <= response_cache_max_vars_bytes in
      let add_str tag s =
        let slen = String.length s in
        if slen > response_cache_max_vars_bytes - Buffer.length buf then false
        else (
          Buffer.add_char buf tag;
          Buffer.add_string buf (string_of_int slen);
          Buffer.add_char buf ':';
          Buffer.add_string buf s;
          Buffer.add_char buf ';';
          fits ())
      in
      let rec add_val (v : Graphql_parser.const_value) =
        if not (fits ()) then false
        else
          match v with
          | `Null ->
              Buffer.add_string buf "N;";
              fits ()
          | `Bool b ->
              Buffer.add_string buf (if b then "B1;" else "B0;");
              fits ()
          | `Int i ->
              Buffer.add_char buf 'I';
              Buffer.add_string buf (string_of_int i);
              Buffer.add_char buf ';';
              fits ()
          | `Float f ->
              Buffer.add_char buf 'F';
              Buffer.add_string buf (Int64.to_string (Int64.bits_of_float f));
              Buffer.add_char buf ';';
              fits ()
          | `String s -> add_str 'S' s
          | `Enum e -> add_str 'E' e
          | `List items ->
              Buffer.add_char buf 'L';
              Buffer.add_string buf (string_of_int (List.length items));
              Buffer.add_char buf '[';
              if not (fits ()) then false
              else if List.for_all add_val items then (
                Buffer.add_char buf ']';
                fits ())
              else false
          | `Assoc fields ->
              let sorted =
                List.sort (fun (k1, _) (k2, _) -> String.compare k1 k2) fields
              in
              Buffer.add_char buf 'A';
              Buffer.add_string buf (string_of_int (List.length sorted));
              Buffer.add_char buf '{';
              if not (fits ()) then false
              else if
                List.for_all (fun (k, v) -> add_str 'K' k && add_val v) sorted
              then (
                Buffer.add_char buf '}';
                fits ())
              else false
      in
      let sorted_vars =
        List.sort (fun (k1, _) (k2, _) -> String.compare k1 k2) variables
      in
      if List.for_all (fun (k, v) -> add_str 'V' k && add_val v) sorted_vars
      then Some (Buffer.contents buf)
      else None

let backing_stamp_is_live ~now = function
  | Graphql_request_context.Stamp_planning { base_path; gen; entry_id } -> (
      let state = Atomic.get Graphql_planning.planning_cache in
      if state.Graphql_planning.pc_gen <> gen then false
      else
        match StringMap.find_opt base_path state.Graphql_planning.pc_entries with
        | Some entry ->
            entry.Graphql_planning.pc_entry_id = entry_id
            && now >= entry.Graphql_planning.cached_at
            && now -. entry.Graphql_planning.cached_at <= Graphql_planning.planning_cache_ttl_s
        | None -> false)
  | Graphql_request_context.Stamp_workspace_memory_ledger { base_path; gen; entry_id } -> (
      let state = Atomic.get Graphql_workspace_memory.workspace_memory_ledger_cache in
      if state.Graphql_workspace_memory.wmc_gen <> gen then false
      else
        match StringMap.find_opt base_path state.Graphql_workspace_memory.wmc_entries with
        | Some entry ->
            entry.Graphql_workspace_memory.wm_entry_id = entry_id
            && Graphql_workspace_memory.is_workspace_memory_entry_live ~now entry
        | None -> false)
  | Graphql_request_context.Stamp_workspace_memory_context { base_path; gen; entry_id } -> (
      let state = Atomic.get Graphql_workspace_memory.workspace_memory_context_cache in
      if state.Graphql_workspace_memory.wmc_gen <> gen then false
      else
        match StringMap.find_opt base_path state.Graphql_workspace_memory.wmc_entries with
        | Some entry ->
            entry.Graphql_workspace_memory.wm_entry_id = entry_id
            && Graphql_workspace_memory.is_workspace_memory_entry_live ~now entry
        | None -> false)
  | Graphql_request_context.Stamp_harness_health { base_path; since; until; gen; entry_id } -> (
      let state = Atomic.get Graphql_harness_health.harness_health_cache in
      if state.Graphql_harness_health.hhc_gen <> gen then false
      else
        let key = { Graphql_harness_health.Harness_health_cache_key.base_path; since; until } in
        match Graphql_harness_health.Graphql_harness_health.HarnessHealthCacheMap.find_opt key state.Graphql_harness_health.hhc_entries with
        | Some entry ->
            entry.Graphql_harness_health.hh_entry_id = entry_id
            && Graphql_harness_health.is_harness_health_entry_live ~now entry
        | None -> false)

module Response_cache_key = struct
  type t = {
    rc_base_path : string;
    rc_query : string;
    rc_operation_name : string option;
    rc_variables_key : string;
  }

  let compare a b =
    match String.compare a.rc_base_path b.rc_base_path with
    | 0 -> (
        match
          Option.compare String.compare a.rc_operation_name b.rc_operation_name
        with
        | 0 -> (
            match String.compare a.rc_variables_key b.rc_variables_key with
            | 0 -> String.compare a.rc_query b.rc_query
            | c -> c)
        | c -> c)
    | c -> c
end

module ResponseCacheMap = Map.Make (Response_cache_key)

type response_cache_entry = {
  rce_seq : int;
  rce_stamps : Graphql_request_context.backing_cache_stamp list;
  rce_preencoded : preencoded_response;
  rce_bytes : int;
}

type response_cache_state = {
  rcs_next_seq : int;
  rcs_entries : response_cache_entry ResponseCacheMap.t;
}

let response_cache : response_cache_state Atomic.t =
  Atomic.make { rcs_next_seq = 0; rcs_entries = ResponseCacheMap.empty }

let response_cache_hits : int Atomic.t = Atomic.make 0

let lookup_response_cache_entry ~now (key : Response_cache_key.t) :
    preencoded_response option =
  match ResponseCacheMap.find_opt key (Atomic.get response_cache).rcs_entries with
  | Some entry when List.for_all (backing_stamp_is_live ~now) entry.rce_stamps
    ->
      Some entry.rce_preencoded
  | Some _ | None -> None

let rec store_response_cache_entry ~now (key : Response_cache_key.t)
    ~(stamps : Graphql_request_context.backing_cache_stamp list) ~(preencoded : preencoded_response) =
  let entry_bytes = String.length preencoded.body in
  if
    entry_bytes > response_cache_max_entry_bytes
    || entry_bytes > response_cache_max_total_bytes
    || not (List.for_all (backing_stamp_is_live ~now) stamps)
  then ()
  else
    let cur = Atomic.get response_cache in
    let live_entries, live_bytes =
      ResponseCacheMap.fold
        (fun k e (acc_map, acc_bytes) ->
          if
            Response_cache_key.compare k key <> 0
            && List.for_all (backing_stamp_is_live ~now) e.rce_stamps
          then (ResponseCacheMap.add k e acc_map, acc_bytes + e.rce_bytes)
          else (acc_map, acc_bytes))
        cur.rcs_entries (ResponseCacheMap.empty, 0)
    in
    let rec evict_to_fit map bytes =
      if
        ResponseCacheMap.cardinal map < response_cache_max_entries
        && bytes + entry_bytes <= response_cache_max_total_bytes
      then (map, bytes)
      else
        let victim =
          ResponseCacheMap.fold
            (fun k e best ->
              match best with
              | None -> Some (k, e)
              | Some (_, best_e) when e.rce_seq < best_e.rce_seq -> Some (k, e)
              | Some _ -> best)
            map None
        in
        match victim with
        | None -> (map, bytes)
        | Some (victim_k, victim_e) ->
            evict_to_fit
              (ResponseCacheMap.remove victim_k map)
              (bytes - victim_e.rce_bytes)
    in
    let fitted_entries, _fitted_bytes = evict_to_fit live_entries live_bytes in
    let seq = cur.rcs_next_seq in
    let entry =
      {
        rce_seq = seq;
        rce_stamps = stamps;
        rce_preencoded = preencoded;
        rce_bytes = entry_bytes;
      }
    in
    let next =
      {
        rcs_next_seq = seq + 1;
        rcs_entries = ResponseCacheMap.add key entry fitted_entries;
      }
    in
    if not (Atomic.compare_and_set response_cache cur next) then
      store_response_cache_entry ~now:(Time_compat.now ()) key ~stamps ~preencoded

module For_testing = struct
  let with_memo_load_observer fn f =
    let prev = Atomic.exchange Graphql_request_context.memo_load_observer (Some fn) in
    Fun.protect ~finally:(fun () -> Atomic.set Graphql_request_context.memo_load_observer prev) f

  let response_cache_hit_count () = Atomic.get response_cache_hits

  let rec clear_response_cache () =
    let cur = Atomic.get response_cache in
    let next =
      { rcs_next_seq = cur.rcs_next_seq; rcs_entries = ResponseCacheMap.empty }
    in
    if not (Atomic.compare_and_set response_cache cur next) then
      clear_response_cache ()
end
