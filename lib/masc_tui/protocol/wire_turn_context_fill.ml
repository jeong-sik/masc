open Result.Syntax

type turn_usage_scope =
  | Usage_per_request
  | Usage_turn_total
  | Usage_conversation_cumulative
  | Usage_scope_unavailable

type turn_input_provenance =
  | Input_measured_request
  | Input_context_estimate
  | Input_agent_held_context

type turn_record_row = {
  absolute_turn : int;
  input_tokens : int option;
  usage_scope : turn_usage_scope;
  input_provenance : turn_input_provenance option;
  context_window : int option;
  provider_context_window : int option;
}

type keeper_turn_records = {
  keeper : string;
  skipped_rows : int;
  rows : turn_record_row list;
}

(* The server clamps [limit] to this (Server_dashboard_http_keeper_read_limits
   .trajectory_max_limit). *)
let keeper_turn_records_max_limit = 500

let keeper_turn_records_path ~keeper ~limit =
  Keeper_turn_records_graphql_query.get_path ~keeper:(String.trim keeper)
    ~limit:(max 1 (min keeper_turn_records_max_limit limit))

let turn_usage_scope_of_wire : Keeper_turn_records_graphql_t.usage_scope -> turn_usage_scope =
  function
  | Per_request -> Usage_per_request
  | Turn_total -> Usage_turn_total
  | Conversation_cumulative -> Usage_conversation_cumulative
  | Unavailable -> Usage_scope_unavailable

let turn_input_provenance_of_wire :
    Keeper_turn_records_graphql_t.input_provenance -> turn_input_provenance =
  function
  | Measured_request -> Input_measured_request
  | Context_estimate -> Input_context_estimate
  | Agent_held_context -> Input_agent_held_context

(* Only the fields the context-fill rule reads are selected. *)
let decode_turn_record_row (row : Keeper_turn_records_graphql_t.row) =
  {
    absolute_turn = row.absolute_turn;
    input_tokens = row.input_tokens;
    usage_scope = turn_usage_scope_of_wire row.usage_scope;
    input_provenance = Option.map turn_input_provenance_of_wire row.input_provenance;
    context_window = row.context_window;
    provider_context_window = row.provider_context_window;
  }

let decode_keeper_turn_records json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Keeper_turn_records_graphql_t.query_root) =
    try
      Ok
        (Keeper_turn_records_graphql_j.read_query_root
           (Yojson.Safe.init_lexer ())
           (Lexing.from_string (Yojson.Safe.to_string normalized)))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("keeper turn records GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("keeper turn records GraphQL JSON error: " ^ msg)
  in
  let records = root.keeper_turn_records in
  let* keeper =
    if String.equal (String.trim records.keeper) "" then
      Error "keeperTurnRecords keeper must not be blank"
    else Ok records.keeper
  in
  let* skipped_rows =
    if records.skipped_rows < 0 then
      Error "keeperTurnRecords skippedRows must not be negative"
    else Ok records.skipped_rows
  in
  Ok { keeper; skipped_rows; rows = List.map decode_turn_record_row records.rows }

(* The same rule Keeper_context_observation_projection applies to the newest
   record: a fill is measured only for per-request usage whose input is a
   count (a dispatched request, or the context an ACP agent counts its
   session holding), against the provider window (else the configured one),
   and never above that window. *)
let turn_record_context_fill (r : turn_record_row) =
  let measured_tokens =
    match r.usage_scope, r.input_provenance with
    | Usage_per_request, Some (Input_measured_request | Input_agent_held_context)
      -> r.input_tokens
    | Usage_per_request, (Some Input_context_estimate | None)
    | ( ( Usage_turn_total | Usage_conversation_cumulative
        | Usage_scope_unavailable )
      , ( Some
            ( Input_measured_request | Input_context_estimate
            | Input_agent_held_context )
        | None ) ) ->
        None
  in
  let window =
    match r.provider_context_window with
    | Some _ as reported -> reported
    | None -> r.context_window
  in
  match measured_tokens, window with
  | Some tokens, Some maximum
    when maximum > 0 && tokens >= 0 && tokens <= maximum ->
      Some (Float.of_int tokens /. Float.of_int maximum)
  | Some _, (Some _ | None) | None, (Some _ | None) -> None
