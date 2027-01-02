module Schema = Gql_field_error.Schema
module Arg = Schema.Arg
module W = Causal_waterfall

type kind = Turn | Passage | Verification | Gap

let kind_typ =
  Schema.enum "CausalWaterfallNodeKind" ~values:
    [ Schema.enum_value "TURN" ~value:Turn
    ; Schema.enum_value "PATCHBAY_PASSAGE" ~value:Passage
    ; Schema.enum_value "VERIFICATION" ~value:Verification
    ; Schema.enum_value "GAP" ~value:Gap
    ]
;;

let gap_typ =
  Schema.enum "CausalWaterfallGap" ~values:
    [ Schema.enum_value "MISSING" ~value:W.Missing
    ; Schema.enum_value "UNREADABLE" ~value:W.Unreadable
    ]
;;

let node_typ =
  let event name typ get =
    Schema.field name ~typ ~args:Arg.[] ~resolve:(fun _ (n : W.node) -> get n.event)
  in
  Schema.obj "CausalWaterfallNode" ~fields:
    [ Schema.field "id" ~typ:(Schema.non_null Schema.guid) ~args:Arg.[]
        ~resolve:(fun _ (n : W.node) -> n.id)
    ; Schema.field "depth" ~typ:(Schema.non_null Schema.int) ~args:Arg.[]
        ~resolve:(fun _ (n : W.node) -> n.depth)
    ; Schema.field "keeper" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
        ~resolve:(fun _ (n : W.node) -> n.keeper)
    ; event "kind" (Schema.non_null kind_typ) (function
        | W.Turn _ -> Turn
        | W.Passage _ -> Passage
        | W.Verification _ -> Verification
        | W.Gap _ -> Gap)
    ; event "turnRef" Schema.string (function
        | W.Turn { turn_ref; _ } | W.Gap { turn_ref; _ } -> Some (Ids.Turn_ref.to_string turn_ref)
        | W.Passage _ | W.Verification _ -> None)
    ; event "recordedAt" Schema.float (function
        | W.Turn { at; _ } | W.Passage { at; _ } | W.Verification { at; _ } -> Some at
        | W.Gap _ -> None)
    ; event "requestLatencyMs" Schema.int (function
        | W.Turn { request_latency_ms; _ } -> request_latency_ms
        | W.Passage _ | W.Verification _ | W.Gap _ -> None)
    ; event "patchId" Schema.string (function
        | W.Passage { patch_id; _ } -> Some patch_id
        | W.Turn _ | W.Verification _ | W.Gap _ -> None)
    ; event "cableId" Schema.string (function
        | W.Passage { cable_id; _ } -> Some cable_id
        | W.Turn _ | W.Verification _ | W.Gap _ -> None)
    ; event "verificationId" Schema.string (function
        | W.Verification { verification_id; _ } -> Some verification_id
        | W.Turn _ | W.Passage _ | W.Gap _ -> None)
    ; event "gap" gap_typ (function
        | W.Gap { reason; _ } -> Some reason
        | W.Turn _ | W.Passage _ | W.Verification _ -> None)
    ]
;;

let edge_typ =
  let kind =
    Schema.enum "CausalWaterfallEdgeKind" ~values:
      [ Schema.enum_value "DELEGATION" ~value:W.Delegated
      ; Schema.enum_value "DELEGATE_COMPLETION" ~value:W.Returned
      ; Schema.enum_value "PATCHBAY_DELIVERY" ~value:W.Delivered
      ; Schema.enum_value "PATCHBAY_WAKE" ~value:W.Woken
      ; Schema.enum_value "VERIFICATION_SUBMISSION" ~value:W.Submitted
      ; Schema.enum_value "VERIFICATION_FOLLOWUP" ~value:W.Followed_up
      ]
  in
  Schema.obj "CausalWaterfallEdge" ~fields:
    [ Schema.field "parentId" ~typ:(Schema.non_null Schema.guid) ~args:Arg.[]
        ~resolve:(fun _ (edge : W.edge) -> edge.parent_id)
    ; Schema.field "childId" ~typ:(Schema.non_null Schema.guid) ~args:Arg.[]
        ~resolve:(fun _ (edge : W.edge) -> edge.child_id)
    ; Schema.field "kind" ~typ:(Schema.non_null kind) ~args:Arg.[]
        ~resolve:(fun _ (edge : W.edge) -> edge.relation)
    ]
;;

let result_typ =
  let list typ = Schema.non_null (Schema.list (Schema.non_null typ)) in
  Schema.obj "CausalWaterfallResult" ~fields:
    [ Schema.field "rootId" ~typ:(Schema.non_null Schema.guid) ~args:Arg.[]
        ~resolve:(fun _ (r : W.t) -> r.root_id)
    ; Schema.field "scopeNotice" ~typ:(Schema.non_null Schema.string) ~args:Arg.[]
        ~resolve:(fun _ _ -> "현재 권한 범위 내 이벤트만 표시")
    ; Schema.field "truncated" ~typ:(Schema.non_null Schema.bool) ~args:Arg.[]
        ~resolve:(fun _ (r : W.t) -> r.truncated)
    ; Schema.field "nodes" ~typ:(list node_typ) ~args:Arg.[]
        ~resolve:(fun _ (r : W.t) -> r.nodes)
    ; Schema.field "edges" ~typ:(list edge_typ) ~args:Arg.[]
        ~resolve:(fun _ (r : W.t) -> r.edges)
    ]
;;

(* A Person may share a Keeper's ordinary reads. This view also discloses
   interactions, so only its owner can include it in a waterfall. *)
let reads_keeper (live : Graphql_request_context.live_ctx) name =
  live.sources.reads_keeper name
  && match Authz_keeper_state.engine_owner live.sources.authz_state.keepers name with
     | Some (Authz_keeper_state.Person (owner, _)) ->
       (match live.caller.principal with
        | Authz_types.Principal.Human user -> Authz_types.User_id.equal user owner
        | Authz_types.Principal.Service _ -> false)
     | Some Authz_keeper_state.Operator | None -> true
;;

let field =
  Schema.io_field "causalWaterfall"
    ~doc:"Retained causal events in either direction. Depth defaults to 6 (0–16), nodes to 64 (1–256). Times are Unix seconds. Request latency measures only the provider call."
    ~typ:(Schema.non_null result_typ)
    ~args:Arg.[ arg "keeper" ~typ:(non_null string); arg "turnRef" ~typ:(non_null string)
              ; arg "maxDepth" ~typ:int; arg "maxNodes" ~typ:int ]
    ~resolve:(fun info () keeper raw_ref max_depth max_nodes ->
      let open Result.Syntax in
      let* live =
        Graphql_field_permissions.authorize_entry info.ctx ~parent:"Query" ~field:"causalWaterfall"
      in
      let check = Graphql_keeper_access.readable ~reads_keeper:(reads_keeper live) in
      let* () = check keeper in
      (* Even a sibling with a valid backing stamp cannot vouch for the
         caller's ownership of every endpoint in this traversal. *)
      Graphql_request_context.taint_response_cache live;
      match Ids.Turn_ref.of_string raw_ref with
      | None -> Error (Gql_field_error.Failed "invalid turnRef")
      | Some turn_ref when not (String.equal (Ids.Turn_ref.to_string turn_ref) raw_ref) ->
        Error (Gql_field_error.Failed "noncanonical turnRef")
      | Some turn_ref ->
        let readable name = Result.is_ok (check name) in
        Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
          W.read ~config:live.workspace_config ~readable ~keeper ~turn_ref ~max_depth ~max_nodes)
        |> Result.map_error (function
          | W.Discovery_unavailable -> Gql_field_error.Unavailable "Causal history unavailable"))
;;
