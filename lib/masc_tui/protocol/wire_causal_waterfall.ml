open Result.Syntax
module G = Causal_waterfall_graphql_t

type node_kind = G.causal_waterfall_node_kind =
  | Node_turn
  | Node_patchbay_passage
  | Node_verification
  | Node_gap

type gap_reason = G.causal_waterfall_gap =
  | Gap_missing
  | Gap_unreadable

type edge_kind = G.causal_waterfall_edge_kind =
  | Edge_delegation
  | Edge_delegate_completion
  | Edge_patchbay_delivery
  | Edge_patchbay_wake
  | Edge_verification_submission
  | Edge_verification_followup

let node_kind_rank = function
  | Node_turn -> 0
  | Node_patchbay_passage -> 1
  | Node_verification -> 2
  | Node_gap -> 3

let equal_node_kind a b = Int.equal (node_kind_rank a) (node_kind_rank b)

let gap_reason_rank = function
  | Gap_missing -> 0
  | Gap_unreadable -> 1

let equal_gap_reason a b = Int.equal (gap_reason_rank a) (gap_reason_rank b)

let edge_kind_rank = function
  | Edge_delegation -> 0
  | Edge_delegate_completion -> 1
  | Edge_patchbay_delivery -> 2
  | Edge_patchbay_wake -> 3
  | Edge_verification_submission -> 4
  | Edge_verification_followup -> 5

let equal_edge_kind a b = Int.equal (edge_kind_rank a) (edge_kind_rank b)

type node = {
  id : string;
  depth : int;
  keeper : string;
  kind : node_kind;
  turn_ref : string option;
  recorded_at : float option;
  request_latency_ms : int option;
  patch_id : string option;
  cable_id : string option;
  verification_id : string option;
  gap : gap_reason option;
}

type edge = {
  parent_id : string;
  child_id : string;
  kind : edge_kind;
}

type waterfall = {
  root_id : string;
  scope_notice : string;
  truncated : bool;
  nodes : node list;
  edges : edge list;
}

type error_class =
  | Error_forbidden
  | Error_invalid_request
  | Error_unavailable

type causal_waterfall_read =
  | Waterfall_ready of waterfall
  | Waterfall_refused of {
      kind : error_class;
      message : string;
    }

let default_scope_notice = "현재 권한 범위 내 이벤트만 표시"
let default_max_depth = 6
let default_max_nodes = 64

let causal_waterfall_path ~keeper ~turn_ref ?max_depth ?max_nodes () =
  Causal_waterfall_graphql_query.get_path ~keeper ~turn_ref ~max_depth ~max_nodes

let require_nonblank ~field value =
  let trimmed = String.trim value in
  if String.equal trimmed "" then
    Error (Printf.sprintf "causalWaterfall %s must not be blank" field)
  else Ok trimmed

let require_nonneg ~field value =
  if value < 0 then
    Error (Printf.sprintf "causalWaterfall %s must be non-negative (got %d)" field value)
  else Ok value

let decode_list ~label f items =
  let rec loop idx acc = function
    | [] -> Ok (List.rev acc)
    | item :: rest -> (
        match f item with
        | Ok value -> loop (idx + 1) (value :: acc) rest
        | Error reason -> Error (Printf.sprintf "%s[%d]: %s" label idx reason))
  in
  loop 0 [] items

let decode_node (n : G.causal_waterfall_node) =
  let* id = require_nonblank ~field:"node.id" n.cwn_id in
  let* depth = require_nonneg ~field:"node.depth" n.cwn_depth in
  let* keeper = require_nonblank ~field:"node.keeper" n.cwn_keeper in
  let* recorded_at =
    match n.cwn_recorded_at with
    | None -> Ok None
    | Some ts when Float.is_finite ts -> Ok (Some ts)
    | Some _ -> Error "causalWaterfall node.recordedAt must be finite"
  in
  let* request_latency_ms =
    match n.cwn_request_latency_ms with
    | None -> Ok None
    | Some ms -> Result.map Option.some (require_nonneg ~field:"node.requestLatencyMs" ms)
  in
  let* gap =
    match (n.cwn_kind, n.cwn_gap) with
    | Node_gap, Some reason -> Ok (Some reason)
    | Node_gap, None ->
        Error "causalWaterfall GAP node must provide gap reason (MISSING or UNREADABLE)"
    | (Node_turn | Node_patchbay_passage | Node_verification), None -> Ok None
    | (Node_turn | Node_patchbay_passage | Node_verification), Some _ ->
        Error "causalWaterfall non-GAP node must not set gap"
  in
  Ok
    {
      id;
      depth;
      keeper;
      kind = n.cwn_kind;
      turn_ref = Wire_common.nonblank_opt_str n.cwn_turn_ref;
      recorded_at;
      request_latency_ms;
      patch_id = Wire_common.nonblank_opt_str n.cwn_patch_id;
      cable_id = Wire_common.nonblank_opt_str n.cwn_cable_id;
      verification_id = Wire_common.nonblank_opt_str n.cwn_verification_id;
      gap;
    }

let decode_edge (e : G.causal_waterfall_edge) =
  let* parent_id = require_nonblank ~field:"edge.parentId" e.cwe_parent_id in
  let* child_id = require_nonblank ~field:"edge.childId" e.cwe_child_id in
  Ok { parent_id; child_id; kind = e.cwe_kind }

let classify_graphql_error_code = function
  | Some ("FORBIDDEN" | "UNAUTHORIZED") -> Error_forbidden
  | Some
      ( "KEEPER_ROSTER_UNAVAILABLE"
      | "UNAVAILABLE"
      | "INTERNAL_ERROR"
      | "INTERNAL_SERVER_ERROR"
      | "TIMEOUT"
      | "SERVICE_UNAVAILABLE" ) ->
      Error_unavailable
  | Some _ | None -> Error_invalid_request

let extract_graphql_error (envelope : Yojson.Safe.t) =
  match envelope with
  | `Assoc fields -> (
      match List.assoc_opt "errors" fields with
      | None | Some `Null | Some (`List []) -> Ok None
      | Some (`List (first :: _)) -> (
          match first with
          | `Assoc err_fields ->
              let message =
                match List.assoc_opt "message" err_fields with
                | Some (`String msg) when not (String.equal (String.trim msg) "") ->
                    String.trim msg
                | Some
                    ( `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _
                    | `List _ | `Null | `String _ )
                | None ->
                    "GraphQL causalWaterfall query returned an error"
              in
              let code =
                match List.assoc_opt "extensions" err_fields with
                | Some (`Assoc ext_fields) -> (
                    match List.assoc_opt "code" ext_fields with
                    | Some (`String c) -> Some c
                    | Some
                        ( `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _
                        | `List _ | `Null )
                    | None ->
                        None)
                | Some
                    ( `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _
                    | `Null | `String _ )
                | None ->
                    None
              in
              Ok (Some (classify_graphql_error_code code, message))
          | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _
          | `List _ ->
              Ok
                (Some
                   ( Error_invalid_request
                   , "GraphQL causalWaterfall query returned an error" )))
      | Some
          ( `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `String _ ) ->
          Error "GraphQL response 'errors' field must be an array")
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Error "GraphQL response envelope must be a JSON object"

let decode_causal_waterfall_read (json : Yojson.Safe.t) =
  let* err_opt = extract_graphql_error json in
  match err_opt with
  | Some (kind, message) -> Ok (Waterfall_refused { kind; message })
  | None -> (
      let* data = Planning_graphql_normalize.extract_data json in
      match
        Causal_waterfall_graphql_j.query_root_of_string
          (Yojson.Safe.to_string data)
      with
      | exception Atdgen_runtime.Oj_run.Error msg ->
          Error ("causalWaterfall GraphQL decode: " ^ msg)
      | exception Yojson.Json_error msg ->
          Error ("causalWaterfall JSON decode: " ^ msg)
      | root ->
          let r = root.causal_waterfall in
          let* root_id = require_nonblank ~field:"rootId" r.cwr_root_id in
          let scope_notice =
            let trimmed = String.trim r.cwr_scope_notice in
            if String.equal trimmed "" then default_scope_notice else trimmed
          in
          let* nodes = decode_list ~label:"nodes" decode_node r.cwr_nodes in
          let* edges = decode_list ~label:"edges" decode_edge r.cwr_edges in
          Ok
            (Waterfall_ready
               {
                 root_id;
                 scope_notice;
                 truncated = r.cwr_truncated;
                 nodes;
                 edges;
               }))
