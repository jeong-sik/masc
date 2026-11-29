(** Broadcast unary handler. *)

open Grpc_svc_common

module T = Masc_grpc_types

(** Broadcast handler: send a message to all agents. *)
let handle_broadcast (workspace_config : Workspace_utils_backend_setup.config) (bytes : string)
  : string
  =
  let req =
    decode_request_or_raise ~rpc:"Broadcast" T.BroadcastRequest.of_bytes_result bytes
  in
  (* A bearer names exactly one agent: with a token-backed identity a wire
     name that disagrees is spoofing, and a role without broadcast rights
     cannot speak at all. An empty wire name takes the authenticated name.
     Tokenless callers have no name to bind against and keep wire behavior. *)
  let auth_rejection =
    match Server_grpc_listener.current_auth_identity () with
    | Some
        ({ auth_token = Some _; resolved_agent_name = Some expected; _ } as identity) ->
      if String.equal req.agent_name expected || String.equal req.agent_name ""
      then if identity.can_broadcast then None else Some "missing_can_broadcast"
      else Some "agent_identity_mismatch"
    | _ -> None
  in
  let req =
    match Server_grpc_listener.current_auth_identity () with
    | Some
        ({ auth_token = Some _; resolved_agent_name = Some expected; _ })
      when String.equal req.agent_name "" -> { req with agent_name = expected }
    | _ -> req
  in
  let result =
    if List.length req.mentions > 1
    then
      T.BroadcastResponse.
        { success = false
        ; seq = 0L
        ; request_id = None
        ; delivery_status = Delivery_not_persisted
        ; delivery_reason = Some "multiple_mention_targets_unsupported"
        ; workspace_persistence_status = Workspace_not_persisted
        ; retry_disposition = Retry_allowed
        }
    else match auth_rejection with
    | Some reason ->
      T.BroadcastResponse.
        { success = false
        ; seq = 0L
        ; request_id = None
        ; delivery_status = Delivery_not_persisted
        ; delivery_reason = Some reason
        ; workspace_persistence_status = Workspace_not_persisted
        ; retry_disposition = Retry_allowed
        }
    | None -> try
      let content =
        if req.mentions = []
        then req.message
        else (
          let mention_prefix =
            String.concat " " (List.map (fun m -> "@" ^ m) req.mentions)
          in
          mention_prefix ^ " " ^ req.message)
      in
      (* An agent broadcasting over gRPC is speaking, same as the MCP tool;
         the request even carries explicit mention targets. *)
      (match
         Workspace.broadcast
           ~audience:Workspace_broadcast.Fleet_conversation
           workspace_config ~from_agent:req.agent_name ~content
       with
       | Ok delivery ->
         let success =
           match delivery.mention_delivery with
           | Workspace_broadcast.Passive
           | Workspace_broadcast.Accepted
           | Workspace_broadcast.Already_accepted -> true
           | Workspace_broadcast.Pending
           | Workspace_broadcast.Deferred _
           | Workspace_broadcast.Rejected _ -> false
         in
         T.BroadcastResponse.
           { success
           ; seq = Int64.of_int delivery.seq
           ; request_id = Some delivery.request_id
           ; delivery_status =
               (match delivery.mention_delivery with
                | Workspace_broadcast.Passive -> Delivery_passive
                | Workspace_broadcast.Accepted -> Delivery_accepted
                | Workspace_broadcast.Already_accepted -> Delivery_already_accepted
                | Workspace_broadcast.Pending -> Delivery_pending
                | Workspace_broadcast.Deferred _ -> Delivery_deferred
                | Workspace_broadcast.Rejected _ -> Delivery_rejected)
           ; delivery_reason =
               Workspace_broadcast.mention_delivery_reason delivery.mention_delivery
           ; workspace_persistence_status = Workspace_persisted
           ; retry_disposition = Retry_do_not_resend
           }
       | Error error ->
         Log.Transport.error
           "gRPC broadcast was not persisted: %s"
           (Workspace.broadcast_error_to_string error);
         T.BroadcastResponse.
           { success = false
           ; seq = 0L
           ; request_id = None
           ; delivery_status = Delivery_not_persisted
           ; delivery_reason = Some (Workspace.broadcast_error_to_string error)
           ; workspace_persistence_status = Workspace_not_persisted
           ; retry_disposition = Retry_allowed
           })
    with
    | Eio.Cancel.Cancelled _ as e -> raise e
    | exn ->
      Log.Transport.error "gRPC broadcast failed: %s" (Printexc.to_string exn);
      T.BroadcastResponse.
        { success = false
        ; seq = 0L
        ; request_id = None
        ; delivery_status = Delivery_outcome_unknown
        ; delivery_reason = Some (Printexc.to_string exn)
        ; workspace_persistence_status = Workspace_persistence_unknown
        ; retry_disposition = Retry_outcome_unknown
        }
  in
  T.BroadcastResponse.to_bytes result
;;
