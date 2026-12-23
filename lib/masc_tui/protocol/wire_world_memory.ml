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

type competing_claim = {
  keeper_id : string;
  claim_sha256 : string;
  claim : string;
  origin : string;
}

type memory_conflict = {
  conflict_id : string;
  description : string;
  member_count : int;
  competing_claims : competing_claim list;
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
  ledger_sha256 : string option;
  claims_count : int;
  facts_count : int;
  conflicts_count : int;
  claims : world_claim list;
  edges : world_memory_edge list;
  active_conflicts : memory_conflict list;
  briefing : world_briefing;
  librarian_writers : librarian_writers_section;
}

type memory_act_answer =
  | Memory_act_done of writer_state
  | Memory_act_refused of { code : string; detail : string option }
  | Memory_act_invalid of string
  | Memory_act_no_writer

let decode_writer_state_string json field =
  let* raw = required_nonblank_string json field in
  match String.lowercase_ascii raw with
  | "open" -> Ok Writer_open
  | "idle" -> Ok Writer_idle
  | "asking" -> Ok Writer_asking
  | "resting" -> Ok Writer_resting
  | "refused_at_bottom" -> Ok Writer_refused_at_bottom
  | "booting" -> Ok Writer_booting
  | "retired" -> Ok Writer_retired
  | "no_writer" -> Ok Writer_no_writer
  | "stopped" ->
      let* reason =
        match optional_nonblank_string json "stop" with
        | Ok (Some r) -> Ok r
        | Ok None -> (
            match optional_nonblank_string json "stopped" with
            | Ok (Some r) -> Ok r
            | Ok None -> (
                match optional_nonblank_string json "stop_reason" with
                | Ok (Some r) -> Ok r
                | Ok None -> Ok "stopped"
                | Error _ as err -> err)
            | Error _ as err -> err)
        | Error _ as err -> err
      in
      Ok (Writer_stopped reason)
  | other -> Error (Printf.sprintf "unknown memory writer state %S" other)

let decode_snapshot_file_opt json =
  match optional_object_field json "snapshot_file" with
  | Ok None -> Ok None
  | Error _ as err -> err
  | Ok (Some sf) -> (
      match optional_nonblank_string sf "sha", optional_int_field sf "bytes" with
      | Ok (Some sha), Ok (Some bytes) ->
          Ok (Some (Snapshot_file_present { sha; bytes = max 0 bytes }))
      | Ok (Some sha), Ok None ->
          Ok (Some (Snapshot_file_present { sha; bytes = 0 }))
      | Ok None, _ -> (
          match optional_nonblank_string sf "fault" with
          | Ok (Some f) -> Ok (Some (Snapshot_file_fault f))
          | Ok None -> Ok None
          | Error _ as err -> err)
      | Error _ as err, _ | _, (Error _ as err) -> err)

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

(* The first Keeper that supports the fact speaks for it in a conflict. *)
let decode_competing_claim (c : World_memory_graphql_t.claim) =
  let* claim_sha256 = world_memory_nonblank "claimId" c.claim_id in
  let* keeper_id =
    match c.supporting_keepers with
    | first :: _ -> world_memory_nonblank "supportingKeepers" first
    | [] -> Error "worldMemory.supportingKeepers must name a Keeper"
  in
  Ok
    {
      keeper_id;
      claim_sha256;
      claim = c.claim;
      origin = world_memory_stage_token c.stage;
    }

let decode_world_memory_conflict (c : World_memory_graphql_t.conflict) =
  let* from_fact_id = world_memory_nonblank "fromFactId" c.from_fact_id in
  let* to_fact_id = world_memory_nonblank "toFactId" c.to_fact_id in
  let* competing_claims = decode_list "members" decode_competing_claim c.members in
  Ok
    {
      conflict_id = from_fact_id ^ ":" ^ to_fact_id;
      description = c.reason;
      member_count = List.length competing_claims;
      competing_claims;
    }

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
      Ok (None, { status = Briefing_missing; text = None; source_ids_count = 0 })
  | Some (d : World_memory_graphql_t.digest) ->
      let* sha256 = world_memory_nonblank "digest.sha256" d.sha256 in
      let* source_ids_count =
        world_memory_nonnegative "digest.factCount" d.fact_count
      in
      let text =
        match String.trim d.text with "" -> None | _ -> Some d.text
      in
      Ok (Some sha256, { status = Briefing_current; text; source_ids_count })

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
  let* ledger_sha256, briefing = decode_world_memory_digest wm.digest in
  let* claims = decode_list "claims" decode_world_memory_claim wm.claims in
  let* edges = decode_list "edges" decode_world_memory_edge wm.edges in
  let* active_conflicts =
    decode_list "conflicts" decode_world_memory_conflict wm.conflicts
  in
  let* librarian_writers = decode_world_memory_writers wm.writers in
  Ok
    {
      ledger_state;
      ledger_sha256;
      claims_count = List.length claims;
      facts_count = List.length claims;
      conflicts_count = List.length active_conflicts;
      claims;
      edges;
      active_conflicts;
      briefing;
      librarian_writers;
    }

let encode_memory_act_request = function
  | Act_resume -> `Assoc [ ("action", `String "resume") ]
  | Act_adopt { observed } ->
      `Assoc [ ("action", `String "adopt"); ("observed", `String observed) ]
  | Act_restart_reading { observed } ->
      `Assoc
        [
          ("action", `String "restart_reading"); ("observed", `String observed);
        ]
  | Act_skip_item { turn_log; line } ->
      `Assoc
        [
          ("action", `String "skip_item");
          ( "target"
          , `Assoc
              [
                ("kind", `String "unreadable_unit");
                ("turn_log", `String turn_log);
                ("line", `Int line);
              ] );
        ]
  | Act_skip_line { offset } ->
      (* [server_dashboard_http_keeper_memory_act.ml] parses integer ["offset"]. *)
      `Assoc [ ("action", `String "skip_line"); ("offset", `Int offset) ]

let decode_memory_act_answer ~status_code json =
  match status_code with
  | 200 ->
      let* st = decode_writer_state_string json "store" in
      Ok (Memory_act_done st)
  | 409 ->
      let* code = required_nonblank_string json "code" in
      let* detail = optional_nonblank_string json "stopped" in
      Ok (Memory_act_refused { code; detail })
  | 400 ->
      let* msg = required_nonblank_string json "error" in
      Ok (Memory_act_invalid msg)
  | 503 -> Ok Memory_act_no_writer
  | other ->
      Error
        (Printf.sprintf "unexpected status code %d for keeper memory act" other)
