open Result.Syntax
open Json_decode_fields
open Wire_common

(* --- Workspace Memory Ledger, Context & Keeper Journal --- *)

let workspace_memory_ledger_path = Workspace_memory_ledger_graphql_query.get_path
let workspace_memory_context_path =
  Workspace_memory_context_graphql_query.get_path

type workspace_ledger_fact = {
  claim_text : string option;
  disposition_kind : string;
  disposition_detail : string option;
  source_state : string;
}

type workspace_memory_ledger = {
  status : string;
  ledger_sha256 : string option;
  claims : (string * string) list;
  conflicts : (string * string) list;
  facts : workspace_ledger_fact list;
}

type workspace_context_obs =
  | Ctx_missing
  | Ctx_unavailable of string
  | Ctx_available of { revision : int; fact_count : int }

type workspace_context_keeper = {
  keeper_id : string;
  ordinary : workspace_context_obs;
  source_bound : workspace_context_obs;
}

(* A failed Keeper inventory leaves no Keeper rows, so the two cases do not
   share a list. *)
type workspace_context_discovery =
  | Discovery_available of workspace_context_keeper list
  | Discovery_unavailable of string

type workspace_memory_context = {
  generated_at : float;
  discovery : workspace_context_discovery;
}

let int_or_zero_k json key =
  match optional_int_field json key with
  | Ok (Some v) -> v
  | Ok None | Error _ -> 0

let float_or_zero_k json key =
  match optional_finite_float json key with
  | Ok (Some v) -> v
  | Ok None | Error _ -> 0.0

let ledger_status_word = function
  | Workspace_memory_ledger_graphql_t.MISSING -> "missing"
  | Workspace_memory_ledger_graphql_t.AVAILABLE -> "available"

let ledger_source_state_word = function
  | Workspace_memory_ledger_graphql_t.PRESENT -> "present"
  | Workspace_memory_ledger_graphql_t.ABSENT -> "absent"
  | Workspace_memory_ledger_graphql_t.UNAVAILABLE -> "unavailable"

let ledger_disposition_kind_word = function
  | Workspace_memory_ledger_graphql_t.CLAIM -> "claim"
  | Workspace_memory_ledger_graphql_t.CONFLICT -> "conflict"
  | Workspace_memory_ledger_graphql_t.EXCLUDED -> "excluded"

let nonblank_ledger_text = function
  | None -> None
  | Some text ->
      let trimmed = String.trim text in
      if String.equal trimmed "" then None else Some trimmed

let decode_workspace_ledger_fact (fact : Workspace_memory_ledger_graphql_t.fact)
    =
  {
    claim_text = nonblank_ledger_text fact.current_claim;
    disposition_kind = ledger_disposition_kind_word fact.disposition.kind;
    disposition_detail = nonblank_ledger_text (Some fact.disposition.detail);
    source_state = ledger_source_state_word fact.source_state;
  }

(* A ledger row's id names it on screen, so a blank one is a malformed reply. *)
let decode_workspace_ledger_entry ~what
    (entry : Workspace_memory_ledger_graphql_t.entry) =
  match nonblank_ledger_text (Some entry.id) with
  | Some id -> Ok (id, entry.text)
  | None -> Error (what ^ " has a blank id")

let decode_workspace_memory_ledger json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Workspace_memory_ledger_graphql_t.query_root) =
    try
      Ok
        (Workspace_memory_ledger_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("workspace memory ledger GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("workspace memory ledger GraphQL JSON error: " ^ msg)
  in
  let ledger = root.Workspace_memory_ledger_graphql_t.workspace_memory_ledger in
  let* claims =
    decode_list "claims" (decode_workspace_ledger_entry ~what:"claim")
      ledger.claims
  in
  let* conflicts =
    decode_list "conflicts" (decode_workspace_ledger_entry ~what:"conflict")
      ledger.conflicts
  in
  Ok
    {
      status = ledger_status_word ledger.status;
      ledger_sha256 = nonblank_ledger_text ledger.ledger_sha256;
      claims;
      conflicts;
      facts = List.map decode_workspace_ledger_fact ledger.facts;
    }

let decode_workspace_context_obs = function
  | Workspace_memory_context_graphql_t.WorkspaceMemoryContextStoreMissing _ ->
      Ctx_missing
  | Workspace_memory_context_graphql_t.WorkspaceMemoryContextStoreUnavailable
      { detail } ->
      Ctx_unavailable detail
  | Workspace_memory_context_graphql_t.WorkspaceMemoryContextStoreAvailable
      { revision; fact_count } ->
      Ctx_available { revision; fact_count }

(* A Keeper's id names its row, so a blank one is a malformed reply. *)
let decode_workspace_context_keeper
    (keeper : Workspace_memory_context_graphql_t.keeper) =
  let keeper_id = String.trim keeper.keeper_id in
  if String.equal keeper_id "" then Error "keeper has a blank keeperId"
  else
    Ok
      {
        keeper_id;
        ordinary = decode_workspace_context_obs keeper.ordinary;
        source_bound = decode_workspace_context_obs keeper.source_bound;
      }

let decode_workspace_memory_context json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Workspace_memory_context_graphql_t.query_root) =
    try
      Ok
        (Workspace_memory_context_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("workspace memory context GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("workspace memory context GraphQL JSON error: " ^ msg)
  in
  let context = root.Workspace_memory_context_graphql_t.workspace_memory_context in
  let* discovery =
    match context.discovery with
    | Workspace_memory_context_graphql_t.WorkspaceMemoryContextDiscovered
        { keepers } ->
        let* keepers =
          decode_list "keepers" decode_workspace_context_keeper keepers
        in
        Ok (Discovery_available keepers)
    | Workspace_memory_context_graphql_t.WorkspaceMemoryContextDiscoveryFailed
        { detail } ->
        Ok (Discovery_unavailable detail)
  in
  Ok { generated_at = context.generated_at; discovery }
