open Result.Syntax

let runtime_resolved_path = Runtime_resolved_graphql_query.get_path

type failover_lane = {
  id : string;
  runtime_ids : string list;
}

type runtime_option = {
  id : string;
  provider_id : string;
  provider : string;
  model : string option;
  declared_reasoning_effort : string option;
  is_local : bool;
  credential_state : Wire_account_usage.credential_state option;
  supports_image_input : bool option;
  supports_image_output : bool option;
}

type runtime_resolved_snapshot = {
  lanes : failover_lane list;
  runtimes : runtime_option list;
}

(* One GraphQL answer of [Query.runtimeResolved] gives the runtimes and the
   lanes, and [decode_runtime_resolved] reads them with one atdgen parse: an
   enum value this client does not know fails the whole read, never half of
   it. *)
let runtime_resolved_graphql json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Runtime_resolved_graphql_t.query_root) =
    try
      Ok
        (Runtime_resolved_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("runtime resolved GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("runtime resolved GraphQL JSON error: " ^ msg)
  in
  Ok root.runtime_resolved

let credential_state_of_graphql :
    Runtime_resolved_graphql_t.credential_state -> Wire_account_usage.credential_state = function
  | Runtime_resolved_graphql_t.Configured -> Wire_account_usage.Credential_configured
  | Runtime_resolved_graphql_t.Not_required -> Wire_account_usage.Credential_not_required
  | Runtime_resolved_graphql_t.Client_managed -> Wire_account_usage.Credential_client_managed
  | Runtime_resolved_graphql_t.Person_scoped -> Wire_account_usage.Credential_person_scoped
  | Runtime_resolved_graphql_t.Missing -> Wire_account_usage.Credential_missing
  | Runtime_resolved_graphql_t.Unconfigured -> Wire_account_usage.Credential_unconfigured

let runtime_option_of_graphql (r : Runtime_resolved_graphql_t.runtime) :
    runtime_option =
  {
    id = r.runtime_id;
    provider_id = r.provider_id;
    provider = r.provider;
    model = Some r.model;
    declared_reasoning_effort = r.declared_reasoning_effort;
    is_local = r.is_local;
    credential_state = Some (credential_state_of_graphql r.credential_state);
    supports_image_input = Some r.supports_image_input;
    supports_image_output = Some r.supports_image_output;
  }

let failover_lane_of_graphql (l : Runtime_resolved_graphql_t.lane) =
  match l.runtime_ids with
  | [] -> Error (Printf.sprintf "failover lane %S has no candidates" l.lane_id)
  | _ :: _ ->
      Ok ({ id = l.lane_id; runtime_ids = l.runtime_ids } : failover_lane)

let rec failover_lanes_of_graphql = function
  | [] -> Ok []
  | lane :: rest ->
      let* lane = failover_lane_of_graphql lane in
      let* rest = failover_lanes_of_graphql rest in
      Ok (lane :: rest)

let decode_runtime_resolved json =
  let* (r : Runtime_resolved_graphql_t.runtime_resolved) =
    runtime_resolved_graphql json
  in
  let* lanes = failover_lanes_of_graphql r.lanes in
  Ok { lanes; runtimes = List.map runtime_option_of_graphql r.runtimes }
