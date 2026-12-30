open Result.Syntax
open Json_decode_fields
open Wire_common

let world_memory_path = World_memory_graphql_query.get_path

let keeper_memory_act_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/memory/act" (percent_encode keeper)

type world_ledger_state =
  | World_ledger_missing
  | World_ledger_available

type briefing_status =
  | Briefing_missing
  | Briefing_current

type writer_state =
  | Writer_open
  | Writer_idle
  | Writer_asking
  | Writer_resting
  | Writer_refused_at_bottom
  | Writer_booting
  | Writer_retired
  | Writer_stopped of string
  | Writer_no_writer

type memory_recovery_act =
  | Act_resume
  | Act_adopt of { observed : string }
  | Act_restart_reading of { observed : string }
  | Act_skip_item of { turn_log : string; line : int }
  | Act_skip_line of { offset : int }

type world_edge_kind =
  | World_edge_supersedes
  | World_edge_refines
  | World_edge_contradicts

let world_edge_kind_rank = function
  | World_edge_supersedes -> 0
  | World_edge_refines -> 1
  | World_edge_contradicts -> 2

let equal_world_edge_kind a b =
  Int.equal (world_edge_kind_rank a) (world_edge_kind_rank b)

type world_memory_edge = {
  from_fact_id : string;
  to_fact_id : string;
  kind : world_edge_kind;
  reason : string;
}

type world_claim = {
  claim_id : string;
  claim : string;
  stage : string;
  supporting_keepers : string list;
  support_count : int;
  category : string;
  scope : string;
}

type memory_conflict = {
  from_claim : world_claim;
  to_claim : world_claim;
  reason : string;
}

type snapshot_file_status =
  | Snapshot_file_present of { sha : string; bytes : int }
  | Snapshot_file_fault of string

type librarian_writer_row = {
  keeper : string;
  state : writer_state;
  available_act_tokens : string list;
  snapshot_file : snapshot_file_status option;
}

type librarian_writers_section =
  | Writers_none_in_process
  | Writers_running of {
      error_count : int;
      warn_count : int;
      keepers : librarian_writer_row list;
    }

type world_briefing = {
  status : briefing_status;
  text : string option;
  source_ids_count : int;
}

type world_memory = {
  ledger_state : world_ledger_state;
  claims : world_claim list;
  edges : world_memory_edge list;
  conflicts : memory_conflict list;
  briefing : world_briefing;
  librarian_writers : librarian_writers_section;
}

type memory_act_answer =
  | Memory_act_done of writer_state
  | Memory_act_refused of { code : string; detail : string option }
  | Memory_act_invalid of string
  | Memory_act_no_writer

let world_memory_nonblank field value =
  match String.trim value with
  | "" -> Error (Printf.sprintf "worldMemory.%s must not be blank" field)
  | trimmed -> Ok trimmed

let world_memory_nonnegative field n =
  if n < 0 then
    Error (Printf.sprintf "worldMemory.%s must not be negative" field)
  else Ok n

(* A claim's stage is its lifecycle token, as the screens parse it. *)
let world_memory_stage_token = function
  | World_memory_graphql_t.Stage_working -> "working"
  | World_memory_graphql_t.Stage_consolidated -> "consolidated"
  | World_memory_graphql_t.Stage_canonical -> "canonical"
  | World_memory_graphql_t.Stage_superseded -> "superseded"
  | World_memory_graphql_t.Stage_molted -> "molted"

let decode_world_memory_claim (c : World_memory_graphql_t.claim) =
  let* claim_id = world_memory_nonblank "claimId" c.claim_id in
  let* support_count =
    world_memory_nonnegative "supportCount" c.support_count
  in
  Ok
    {
      claim_id;
      claim = c.claim;
      stage = world_memory_stage_token c.stage;
      supporting_keepers = c.supporting_keepers;
      support_count;
      category = c.category;
      scope = c.scope;
    }

let decode_world_memory_edge (e : World_memory_graphql_t.edge) =
  let* from_fact_id = world_memory_nonblank "fromFactId" e.from_fact_id in
  let* to_fact_id = world_memory_nonblank "toFactId" e.to_fact_id in
  let kind =
    match e.kind with
    | World_memory_graphql_t.Edge_supersedes -> World_edge_supersedes
    | World_memory_graphql_t.Edge_refines -> World_edge_refines
    | World_memory_graphql_t.Edge_contradicts -> World_edge_contradicts
  in
  Ok ({ from_fact_id; to_fact_id; kind; reason = e.reason } : world_memory_edge)

module Claims_by_id = Map.Make (String)

(* The server lists an edge only when it lists both claims. *)
let world_memory_conflicts ~claims edges =
  let by_id =
    List.fold_left
      (fun by_id (c : world_claim) -> Claims_by_id.add c.claim_id c by_id)
      Claims_by_id.empty claims
  in
  let listed id =
    match Claims_by_id.find_opt id by_id with
    | Some claim -> Ok claim
    | None -> Error (Printf.sprintf "claim %s is not in worldMemory.claims" id)
  in
  edges
  |> List.filter (fun (e : world_memory_edge) ->
         equal_world_edge_kind e.kind World_edge_contradicts)
  |> decode_list "edges" (fun (e : world_memory_edge) ->
         let* from_claim = listed e.from_fact_id in
         let* to_claim = listed e.to_fact_id in
         Ok { from_claim; to_claim; reason = e.reason })

let world_memory_act_token = function
  | World_memory_graphql_t.Act_resume -> "resume"
  | World_memory_graphql_t.Act_adopt -> "adopt"
  | World_memory_graphql_t.Act_restart_reading -> "restart_reading"
  | World_memory_graphql_t.Act_skip_item -> "skip_item"
  | World_memory_graphql_t.Act_skip_line -> "skip_line"

let decode_world_memory_snapshot_file (f : World_memory_graphql_t.snapshot_file)
    =
  match f.kind with
  | World_memory_graphql_t.Snapshot_present -> (
      match (f.sha, f.bytes) with
      | Some sha, Some bytes ->
          let* sha = world_memory_nonblank "snapshotFile.sha" sha in
          let* bytes = world_memory_nonnegative "snapshotFile.bytes" bytes in
          Ok (Snapshot_file_present { sha; bytes })
      | _ -> Error "worldMemory.snapshotFile PRESENT needs sha and bytes")
  | World_memory_graphql_t.Snapshot_absent -> Ok (Snapshot_file_fault "absent")
  | World_memory_graphql_t.Snapshot_not_a_snapshot_file ->
      Ok (Snapshot_file_fault "not_a_snapshot_file")
  | World_memory_graphql_t.Snapshot_not_read ->
      Ok (Snapshot_file_fault "not_read")

let decode_world_memory_writer (w : World_memory_graphql_t.writer) =
  let* keeper = world_memory_nonblank "keeper" w.keeper in
  let* state =
    match w.state with
    | World_memory_graphql_t.Writer_booting -> Ok Writer_booting
    | World_memory_graphql_t.Writer_retired -> Ok Writer_retired
    | World_memory_graphql_t.Writer_idle -> Ok Writer_idle
    | World_memory_graphql_t.Writer_asking -> Ok Writer_asking
    | World_memory_graphql_t.Writer_resting -> Ok Writer_resting
    | World_memory_graphql_t.Writer_refused_at_bottom ->
        Ok Writer_refused_at_bottom
    | World_memory_graphql_t.Writer_stopped -> (
        match w.stop_reason with
        | Some reason ->
            let* reason = world_memory_nonblank "stopReason" reason in
            Ok (Writer_stopped reason)
        | None -> Error "worldMemory STOPPED writer needs stopReason")
  in
  let* snapshot_file =
    match w.snapshot_file with
    | None -> Ok None
    | Some f ->
        let* status = decode_world_memory_snapshot_file f in
        Ok (Some status)
  in
  Ok
    {
      keeper;
      state;
      available_act_tokens = List.map world_memory_act_token w.available_acts;
      snapshot_file;
    }

let decode_world_memory_writers = function
  | None -> Ok Writers_none_in_process
  | Some (w : World_memory_graphql_t.writers) ->
      let* error_count = world_memory_nonnegative "errorCount" w.error_count in
      let* warn_count = world_memory_nonnegative "warnCount" w.warn_count in
      let* keepers =
        decode_list "writers.keepers" decode_world_memory_writer w.keepers
      in
      Ok (Writers_running { error_count; warn_count; keepers })

(* The digest is the briefing: no digest is a missing briefing. *)
let decode_world_memory_digest = function
  | None ->
      Ok { status = Briefing_missing; text = None; source_ids_count = 0 }
  | Some (d : World_memory_graphql_t.digest) ->
      let* source_ids_count =
        world_memory_nonnegative "digest.factCount" d.fact_count
      in
      let text =
        match String.trim d.text with "" -> None | _ -> Some d.text
      in
      Ok { status = Briefing_current; text; source_ids_count }

let decode_world_memory json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : World_memory_graphql_t.query_root) =
    try
      Ok
        (World_memory_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("worldMemory GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg -> Error ("worldMemory GraphQL JSON error: " ^ msg)
  in
  let wm = root.World_memory_graphql_t.world_memory in
  let ledger_state =
    match wm.state with
    | World_memory_graphql_t.World_missing -> World_ledger_missing
    | World_memory_graphql_t.World_available -> World_ledger_available
  in
  let* briefing = decode_world_memory_digest wm.digest in
  let* claims = decode_list "claims" decode_world_memory_claim wm.claims in
  let* edges = decode_list "edges" decode_world_memory_edge wm.edges in
  let* conflicts = world_memory_conflicts ~claims edges in
  let* librarian_writers = decode_world_memory_writers wm.writers in
  Ok
    {
      ledger_state;
      claims;
      edges;
      conflicts;
      briefing;
      librarian_writers;
    }

let act_fields = function
  | Act_resume -> (World_memory_graphql_t.Act_resume, [])
  | Act_adopt { observed } -> (World_memory_graphql_t.Act_adopt, [ ("observed", `String observed) ])
  | Act_restart_reading { observed } ->
      (World_memory_graphql_t.Act_restart_reading, [ ("observed", `String observed) ])
  | Act_skip_item { turn_log; line } ->
      let target =
        `Assoc
          [ ("kind", `String "unreadable_unit"); ("turn_log", `String turn_log); ("line", `Int line) ]
      in
      (World_memory_graphql_t.Act_skip_item, [ ("target", target) ])
  | Act_skip_line { offset } ->
      (World_memory_graphql_t.Act_skip_line, [ ("offset", `Int offset) ])

let encode_memory_act_request act =
  let kind, fields = act_fields act in
  `Assoc (("action", `String (world_memory_act_token kind)) :: fields)

(* [store_fields] in [server_dashboard_http_keeper_memory_act.ml]. *)
let decode_act_store json =
  let* store = required_string_field json "store" in
  let optional =
    if String.equal store "stopped" then [ "stopped"; "expected_snapshot"; "observed_snapshot"; "raised" ]
    else []
  in
  let* _ =
    object_fields ~context:"memory recovery" ~required:[ "ok"; "keeper"; "action"; "store" ]
      ~optional json
  in
  match store with
  | "open" -> Ok Writer_open
  | "booting" -> Ok Writer_booting
  | "no_writer" -> Ok Writer_no_writer
  | "stopped" ->
      let* reason = required_nonblank_string json "stopped" in
      Ok (Writer_stopped reason)
  | other -> Error (Printf.sprintf "unknown memory store state %S" other)

let decode_memory_act_answer ~keeper ~act ~status_code json =
  let* ok = required_bool_field json "ok" in
  let named () =
    let* who = required_string_field json "keeper" in
    let* action = required_string_field json "action" in
    let expected = world_memory_act_token (fst (act_fields act)) in
    if String.equal who keeper && String.equal action expected && String.trim keeper <> "" then Ok ()
    else Error "memory recovery receipt for a different Keeper or action"
  in
  let has key = match json with `Assoc fields -> List.mem_assoc key fields | _ -> false in
  let refusal () =
    let* () = named () in
    if ok || has "store" || has "error" then Error "inconsistent memory recovery refusal"
    else
      let* code = required_string_field json "code" in
      if code <> "" && String.equal code (String.trim code) then Ok code
      else Error "invalid memory recovery refusal code"
  in
  match status_code with
  | 200 ->
      let* () = named () in
      let* st = decode_act_store json in
      if not ok then Error "inconsistent memory recovery receipt"
      else Ok (Memory_act_done st)
  | 409 ->
      let* code = refusal () in
      let* detail = optional_nonblank_string json "stopped" in
      Ok (Memory_act_refused { code; detail })
  | 400 ->
      let* code = required_string_field json "code" in
      let* msg = required_nonblank_string json "error" in
      if ok || code <> "invalid_request" || has "keeper" || has "action" || has "store"
      then Error "unexpected memory recovery request error"
      else Ok (Memory_act_invalid msg)
  | 503 ->
      let* code = refusal () in
      if String.equal code "no_writer_in_process" && not (has "stopped") then Ok Memory_act_no_writer
      else Error "unexpected memory writer failure"
  | other ->
      Error
        (Printf.sprintf "unexpected status code %d for keeper memory act" other)
