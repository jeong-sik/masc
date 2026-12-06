open Server_auth

let path = "/api/v1/play/events"
type change = Snapshot | Machine | Seats | Room | Keeper of string

let change_of_payload ~machine = function
  | `Assoc fields ->
    let string key = match List.assoc_opt key fields with Some (`String value) -> Some value | _ -> None in
    let named = Option.exists (fun name -> not (String.equal name "")) (string "name") in
    let timestamp = match List.assoc_opt "ts_unix" fields with
      | Some (`Float value) -> Float.is_finite value
      | Some (`Int _) -> true
      | _ -> false in
    (match string "type" with
     | Some kind when String.equal kind Workspace_dataset_event.event_type ->
       (match Workspace_dataset_event.of_fields fields with
        | Error _ -> None
        | Ok dataset ->
          let kind = Workspace_dataset_event.kind dataset in
          if kind = `Machine_live
             && Option.bind (string "machine") Machine_lane.of_wire <> Some machine then None
          else List.assoc_opt kind
            [ `Machine_live, Machine; `Play_room, Room; `Play_seats, Seats
            ; `Lanes, Snapshot; `Clients, Seats ])
     | Some "keeper_composite_changed" when named && timestamp -> Option.map (fun name -> Keeper name) (string "name")
     | Some "keeper_phase_changed" when named && timestamp ->
       (match Option.bind (string "prev_phase") Keeper_state_machine.phase_of_string,
              Option.bind (string "new_phase") Keeper_state_machine.phase_of_string with
        | Some _, Some _ -> Option.map (fun name -> Keeper name) (string "name") | _ -> None)
     | Some _ | None -> None)
  | `List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null -> None

(* When the next invited player's credential expires, so the stream can
   re-read the seats then. An authorization log that cannot be read leaves
   no deadline to trust, and the stream closes. *)
let observe_seat_expiry () =
  Play_seat.next_seat_expiry ()
  |> Result.map_error (fun detail ->
    Log.Auth.warn "Play seat expiry cannot be read: %s" detail)

let frame change =
  let fields = match change with
    | Snapshot -> ["change", `String "snapshot"]
    | Machine -> ["change", `String "machine"]
    | Seats -> ["change", `String "seats"]
    | Room -> ["change", `String "room"]
    | Keeper name -> ["change", `String "keeper"; "keeper", `String name] in
  Sse_wire.format_event_yojson ~event_type:"play" (`Assoc fields)

let unavailable = Sse_wire.format_event_yojson ~event_type:"unavailable" (`Assoc [])

let query request =
  let fields = Uri.query (Uri.of_string request.Httpun.Request.target) in
  let value key = match List.filter (fun (name, _) -> String.equal name key) fields with
    | [] -> Ok None
    | [_, [value]] -> Ok (Some value)
    | _ -> Error "ambiguous Play observation scope" in
  let open Result.Syntax in
  let* machine = value "machine" in
  let* machine = match Option.bind machine Machine_lane.of_wire with
    | Some machine -> Ok machine | None -> Error "machine must be msx or dos" in
  let* client = value "client_id" in
  let* () = if List.for_all (fun (key, _) -> List.mem key ["machine"; "client_id"]) fields
    then Ok () else Error "unknown Play observation scope" in
  let* presence = match client with
    | None -> Ok None
    | Some play_client ->
      let scope : Play_room_presence.scope = { play_client; machine } in
      Play_room_presence.presence_action Play_room.Join scope
      |> Result.map (fun _ -> Some scope)
      |> Result.map_error Play_room.error_message in
  Ok (machine, presence)

type sse_credential =
  { role : Masc_domain.agent_role
  ; narrowing : Auth.permission_narrowing
  ; binding : Auth_gate.binding
  ; expires_at : float option
  }

let multi_account_binding_active ~binding =
  Server_auth_context.multi_account_binding_active
    ~permission:Masc_domain.CanPlayMachine
    binding

let serve ~state ~name ~reqd ~sw ~clock ~machine ~presence (credential : sse_credential) =
  let scope = Mcp_server.workspace_scope state in
  let config = scope.config in
  let current () =
    Option.exists (fun active -> active == state) (current_server_state ())
    && Mcp_server.Workspace_scope_epoch.equal scope.epoch (Mcp_server.workspace_scope state).epoch
    && multi_account_binding_active ~binding:credential.binding
  in
  let client_id = Sse.fresh_client_id () in
  let id = "play-observation-" ^ string_of_int client_id in
  let response = Server_sse_response.respond ~sw ~clock
      ~stalled_after_s:Server_mcp_transport_http_headers.sse_stalled_after_s
      ~flush_headers_immediately:true reqd
      (Httpun.Response.create ~headers:(Httpun.Headers.of_list
        (Http_server_eio.Response.scoped_headers () @
         Server_sse_headers.stream Private_no_store)) `OK) in
  Server_sse_response.serve ~sw response (fun () ->
    Eio.Switch.run (fun connection ->
      let stopped, stop = Eio.Promise.create () in
      let joined = ref false in
      let role = credential.role in
      let narrowing = credential.narrowing in
      let presence_call f presence = f ~base_path:config.base_path ~agent_name:name ~role
          ?narrowing:(Some narrowing) ~scope:presence ~sse_client_id:client_id in
      let disconnect () = Option.iter (fun presence ->
        match presence_call Play_room_presence.disconnect presence with
        | Ok () -> ()
        | Error _ -> Log.Server.warn "Play observation presence cleanup failed") presence in
      Eio.Switch.on_release connection (fun () ->
        Sse.unsubscribe_external id;
        ignore (Eio.Promise.try_resolve stop ());
        disconnect ());
      let sync_presence () = match presence with
        | None -> true
        | Some presence ->
          let apply_participation participation =
            match participation with
            | Error _ -> false
            | Ok Play_participation.Departed -> disconnect (); joined := false; true
            | Ok Play_participation.Connected ->
              if !joined then Result.is_ok (presence_call Play_room_presence.renew presence)
              else match presence_call Play_room_presence.connect presence with
                | Ok Play_room_presence.Connected -> joined := true; true
                | Ok Play_room_presence.Stale | Error _ -> false
          in
          multi_account_binding_active ~binding:credential.binding
          &&
          (match Play_participation.with_lock ~base_path:config.base_path (fun lock ->
             let participation =
               match credential.role with
               | Masc_domain.Admin | Masc_domain.Player ->
                 Play_participation.read_for_seat ~lock ~base_path:config.base_path ~name
               | Masc_domain.Worker -> Ok Play_participation.Connected
             in
             apply_participation participation) with
           | Ok admitted -> admitted | Error _ -> false) in
      (* A play token gets a Keeper's changes only while that Keeper holds the
         seat of this machine (RFC keeper-events-reach-their-readers §6-4). The
         stream's own fiber refreshes the holder; the reader only reads it, so
         it does not block the publisher that asks. An unreadable seat passes no
         Keeper's changes; the seat route reports the same failure to the page. *)
      let seat_holders = Atomic.make [] in
      let refresh_seat_holders () =
        Atomic.set seat_holders
          (match machine with
           | Machine_lane.Msx -> []
           | Machine_lane.Dos ->
             (match Server_play_seat_observation.read ~config with
              | Ok (Server_play_seat_observation.Seat_machine { controller = Some holder; saves_name = _ }) ->
                [ holder ]
              | Ok (Server_play_seat_observation.Seat_machine { controller = None; saves_name = _ })
              | Ok Server_play_seat_observation.Seat_no_machine
              | Error (_ : string) -> []))
      in
      let may_read = function
        | Sse_about.Workspace -> true
        | Sse_about.Operators -> false
        | Sse_about.Keeper keeper ->
          List.mem (Authz_types.Engine_name.to_string keeper) (Atomic.get seat_holders)
      in
      refresh_seat_holders ();
      let queue = Server_sse_pump.Queue.create ~max_queued_events:Sse.stream_capacity in
      let expiry_wake = Eio.Stream.create 1 in
      let expiry_mu = Stdlib.Mutex.create () in
      let wake_expiry () = Stdlib.Mutex.protect expiry_mu (fun () ->
        if Eio.Stream.is_empty expiry_wake then Eio.Stream.add expiry_wake ()) in
      Sse.subscribe_external
        ~observer_instance_id:(Server_observer_scope.instance_id scope) ~id ~may_read
        ~is_alive:(fun () -> not (Server_sse_response.is_closed response))
        ~callback:(fun event -> Option.iter (fun change ->
          Server_sse_pump.Queue.push queue change;
          match change with Seats | Snapshot -> wake_expiry () | Machine | Room | Keeper _ -> ())
          (change_of_payload ~machine event.Sse.ext_payload)) ();
      (* The subscription exists before the client is told to read. A commit
         during its initial GET queues another invalidation. *)
      Server_sse_pump.Queue.push queue Snapshot;
      let guard () = current () && sync_presence () in
      let pump () = Server_sse_pump.run ~source:(Server_sse_pump.Queue.source queue)
          ~step:(fun change ->
            (* A DOS controller changing hands announces only a Machine change
               (Machine_live), so it refreshes the holder too. *)
            (match change with
             | Seats | Snapshot | Machine -> refresh_seat_holders ()
             | Room | Keeper _ -> ());
            if guard () then Server_sse_pump.Send (frame change) else Send_last unavailable)
          ~closed:(fun () -> Server_sse_response.await_closed response)
          ~send:(Server_sse_response.send response) |> ignore in
      let transport () =
        if guard () then (
        Server_machine_spectator.start ~sw:connection ~clock ~stop_promise:stopped ~machine ~config;
        (* The credential and the seat are checked again every keepalive
           interval, also while changes flow, and the check renews the seat.
           The response writes the keepalive itself. *)
        Eio.Fiber.fork_daemon ~sw:connection (fun () ->
          let rec recheck () =
            Eio.Time.sleep clock Server_mcp_transport_http_headers.sse_ping_interval_s;
            if guard () then recheck ()
            else (
              ignore (Server_sse_response.send response unavailable);
              Server_sse_response.close response) in
          recheck (); `Stop_daemon);
        Eio.Fiber.fork_daemon ~sw:connection (fun () ->
          let rec deadlines () =
            match observe_seat_expiry () with
            | Error () ->
              ignore (Server_sse_response.send response unavailable);
              Server_sse_response.close response
            | Ok next ->
              (* A boundary may pass between the initial invalidation and
                 this scan. Resync after the scan as well as at its deadline. *)
              Server_sse_pump.Queue.push queue Seats;
              let changed () = Eio.Stream.take expiry_wake in
              (match next with
               | None -> changed ()
               | Some at -> ignore (Eio.Fiber.first changed (fun () -> Wall_deadline.sleep_until at)));
              deadlines () in
          deadlines (); `Stop_daemon);
        pump ())
        else ignore (Server_sse_response.send response unavailable) in
      let expiry () =
        match credential.expires_at with
        | None ->
          Eio.Promise.await (Mcp_server.workspace_scope_replaced scope)
        | Some at ->
          Wall_deadline.sleep_until at
      in
      ignore (Eio.Fiber.first
        (fun () -> transport ())
        (fun () -> Eio.Fiber.first expiry
          (fun () -> Eio.Promise.await (Mcp_server.workspace_scope_replaced scope))));
      (* The spectator is a child of this switch. Stop it before waiting for
         children; on_release alone runs too late on an ordinary disconnect. *)
      ignore (Eio.Promise.try_resolve stop ())))

let expires_at_of_multi_account ~(authz_state : Authz_state.t) (caller : Auth_gate.authenticated) =
  Server_auth_context.multi_account_binding_expires_at ~state:authz_state caller.Auth_gate.binding

let add_routes router =
  let respond_refusal request reqd code message =
    let status, json = Server_refusal.to_status_and_json (Server_refusal.make code message) in
    respond_json_value_with_cors ~status request reqd json in
  router |> Server_route.get (Server_route.Token_permission Masc_domain.CanPlayMachine) path
    (fun state name request reqd ->
      match query request with
      | Error detail ->
          respond_refusal request reqd Server_refusal.Code.(Play Invalid_play_observation) detail
      | Ok (machine, presence) ->
        (match Server_auth_context.current () with
         | Some { Server_auth_context.caller; state = authz_state } ->
           (match state.Mcp_server.sw, state.clock with
            | None, _ | _, None ->
              respond_refusal request reqd Server_refusal.Code.Not_ready
                "Play observation is not ready"
            | Some sw, Some clock ->
              let expires_at = expires_at_of_multi_account ~authz_state caller in
              serve ~state ~name ~reqd ~sw ~clock ~machine ~presence
                { role = caller.Auth_gate.role
                ; narrowing = caller.Auth_gate.narrowing
                ; binding = caller.Auth_gate.binding
                ; expires_at
                })
         | None -> Server_auth_gate_wrappers.respond_engine_starting reqd))

module For_testing = struct
  let observe_seat_expiry = observe_seat_expiry
  let multi_account_binding_active = multi_account_binding_active
  let expires_at_of_multi_account = expires_at_of_multi_account
end
