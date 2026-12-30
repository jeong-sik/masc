module Http = Http_server_eio
module Pool = Server_workspace_pool
module Session = Server_workspace_terminal_session
module Readers = Server_keeper_event_readers
module Ws = Ws_direct_core.Endpoint
module Wsd = Ws.Wsd
module Message = Ws_direct_core.Connection.Message

let admin () =
  match Server_auth_context.current (), Readers.current () with
  | Some { caller; _ }, Some admission when Server_auth_context.is_admin_session caller ->
    Some admission
  | (Some _ | None), (Some _ | None) -> None
;;

let expose_controls view =
  let admission = admin () in
  let guest = function
    | `Assoc fields ->
      let allowed =
        match admission, List.assoc_opt "keeper" fields with
        | Some auth, Some (`String keeper) when Keeper_config.validate_name keeper ->
          Readers.manages_operator auth ~keeper
        | _ -> false
      in
      `Assoc (("operator_console", `Bool allowed) :: List.remove_assoc "operator_console" fields)
    | row -> row
  in
  let map key f = function
    | `Assoc fields ->
      `Assoc (List.map (fun (k, value) -> k, if String.equal k key then f value else value) fields)
    | value -> value
  in
  let guests = function `List rows -> `List (List.map guest rows) | value -> value in
  map "worker" (map "usage" (map "guests" guests)) view
;;

let close_code = function
  | Session.Finished -> 1000
  | Disconnected -> 1001
  | Protocol -> 1008
  | Denied -> 4403
  | Changed -> 4409
  | Stalled -> 4408
  | Time_limit -> 4410
  | Unavailable -> 4503
;;

let send ws (event : Session.event) =
  if not (Wsd.is_closed ws) then
    match event with
    | Ready -> Wsd.send_text ws "ready"
    | Written -> Wsd.send_text ws "written"
    | Output bytes -> Wsd.send_binary ws bytes
    | Ping -> Wsd.send_ping ws ()
    | Closed reason -> Wsd.send_close ws ~code:(close_code reason) ()
;;

let audit config actor (target : Pool.terminal_target) ~id outcome =
  Audit_log.log_action config ~agent_id:actor ~action:(Audit_log.Custom "firecracker_terminal")
    ~details:(`Assoc ["id", `String id; "worker", `String target.worker;
                      "keeper", `String target.keeper; "generation", `String target.generation])
    ~outcome ()
;;

let handlers ~sw ~clock ~config ~actor ~pool ~admission ws =
  let base_path = config.Workspace_utils.base_path in
  let allowed (target : Pool.terminal_target) =
    Readers.manages_operator admission ~keeper:target.keeper
  in
  let launch (target : Pool.terminal_target) serve =
    match Pool.terminal_selection pool target with
    | Error (Pool.Changed | Busy | Protected | Invalid) -> Session.Changed
    | Error Unavailable -> Session.Unavailable
    | Ok selection ->
      let id = Random_id.hex ~bytes:16 in
      let record = audit config actor target ~id in
      (* Record the attempt before opening SSH. Only the scope and its
         outcome go to the audit log. Never copy either byte stream. *)
      record Audit_log.Deferred;
      Eio.Switch.run (fun scope ->
        let outcome = ref (Audit_log.Failure "interrupted") in
        Eio.Switch.on_release scope (fun () -> record !outcome);
        if not (allowed target) then Session.Denied
        else
          match Server_workspace_pool_worker.with_terminal ~base_path ~selection
                  ~worker:target.worker ~keeper:target.keeper ~generation:target.generation serve with
          | Ok Shell_closed -> outcome := Audit_log.Success; Session.Finished
          | Ok Guest_time_limit ->
            outcome := Audit_log.Failure "guest terminal time limit";
            Session.Time_limit
          | Error _ -> Session.Unavailable)
  in
  let receive =
    Session.connect ~sw ~clock ~allowed ~assigned:(Pool.still_assigned pool) ~launch ~send:(send ws)
  in
  let disconnect () = receive Session.Disconnect in
  Ws.handlers
    ~on_message:(fun (message : Message.t) ->
      let bytes = Bigstringaf.to_string message.payload in
      receive (match message.kind with Text -> Session.Control bytes | Binary -> Session.Input bytes))
    ~on_pong:(fun _ -> receive Session.Pong)
    ~on_close:(fun ~code:_ ~reason:_ -> disconnect ())
    ~on_error:(fun _ -> disconnect ())
    ~on_eof:disconnect ()
;;

let same_origin request =
  match Server_request_authority.current () with
  | None -> false
  | Some request_authority ->
    match Server_auth.classify_request_origin ~request_authority request with
    | Single_origin { admission = Same_origin; _ } -> true
    | Single_origin { admission = (Allowed_dev_origin | Rejected); _ }
    | Missing_origin | Multiple_origins | Malformed_origin -> false
;;

let add_routes ~transport_sw ~clock ~controller router =
  let module Upgrade = Server_websocket_upgrade in
  let limit n = if n = 0 then Session.max_frame else min Session.max_frame n in
  Server_route.ws_get "/api/v1/infra/sandboxes/workspace-pool/terminal"
    (fun ~upgrade request reqd ->
      Server_auth_gate_wrappers.with_private_token_permission_auth ~permission:Masc_domain.CanAdmin
        (fun state actor _clean reqd ->
          match admin (), upgrade with
          | Some admission, Some upgrade
            when same_origin request && not (String.contains request.Httpun.Request.target '?') ->
            let config = Mcp_server.workspace_config state in
            let pool = controller config.base_path in
            (match Upgrade.respond_and_drive_upgrade ~upgrade ~reqd
                     ~max_message:(limit (Upgrade.max_inbound_message_bytes ()))
                     ~max_frame:(limit (Upgrade.max_inbound_frame_bytes ()))
                     ~handler:(handlers ~sw:transport_sw ~clock ~config ~actor ~pool ~admission) with
             | Ok () -> ()
             | Error _ -> Http.Response.text ~status:`Bad_request "Invalid terminal upgrade" reqd)
          | Some _, None when same_origin request && not (String.contains request.Httpun.Request.target '?') ->
            Http.Response.text ~status:`Upgrade_required "WebSocket required" reqd
          | (Some _ | None), (None | Some _) ->
            Http.Response.text ~status:`Forbidden "Same-origin administrator session required" reqd)
        request reqd)
    router
;;
