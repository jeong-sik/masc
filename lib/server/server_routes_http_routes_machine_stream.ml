module Live = Server_routes_http_routes_lane_addons
module Scope = Server_observer_scope
module Response = Server_sse_response

let path = "/api/v1/machines/stream"
let permission = Masc_domain.CanPlayMachine

let decode_machine = function
  | ["machine", name] ->
      Option.to_result ~none:"unknown machine" (Machine_lane.of_wire name)
  | _ -> Error "the stream requires exactly one machine parameter"

let invalidates ~machine (event : Sse.external_event) =
  match event.ext_payload with
  | `Assoc fields when List.assoc_opt "type" fields =
                       Some (`String Workspace_dataset_event.event_type) ->
      (match Workspace_dataset_event.of_fields fields with
       | Ok dataset ->
           dataset = Machine_live { machine } || dataset = Lanes || dataset = Play_seats
       | Error _ -> false)
  | `Assoc _ | `List _ | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `Null -> false

let unavailable = Sse_wire.format_event_yojson ~event_type:"unavailable" (`Assoc [])

(* The viewer is told what the read refused with, not only that it did. A
   screen that cannot be shown for a reason it can name (a worker whose output
   this server cannot read, a missing screen reference) would otherwise look
   the same as a machine that is simply off. *)
let unavailable_because detail =
  Sse_wire.format_event_yojson ~event_type:"unavailable" (`Assoc ["detail", `String detail])

type sent_sample =
  | Initial
  | Unavailable
  | No_machine
  | Frame of Live.since

let multi_account_caller_active (caller : Auth_gate.authenticated) =
  Server_auth_context.multi_account_binding_active ~permission caller.Auth_gate.binding

let serve ~sw ~clock ~state ~owner ~machine ~may_read reqd =
  let config = Scope.stream_config owner in
  let caller_opt = Server_auth_context.current () in
  let current () =
    Option.exists (fun active -> active == state) (Server_auth.current_server_state ())
    && Scope.stream_is_current owner
  in
  let authorized () =
    current ()
    &&
    match caller_opt with
    | Some { Server_auth_context.caller; state = _ } ->
      multi_account_caller_active caller && current ()
    | None -> false
  in
  let headers = Httpun.Headers.of_list
      (Http_server_eio.Response.scoped_headers ()
       @ Server_sse_headers.stream Private_no_store
       @ [ Sse_wire.instance_header, Scope.stream_instance owner
         ; Server_mcp_transport_http_headers.observer_idle_timeout_header,
           string_of_int Server_mcp_transport_http_headers.observer_idle_timeout_ms ]) in
  let response = Response.respond ~sw ~clock ~flush_headers_immediately:true
      ~stalled_after_s:Server_mcp_transport_http_headers.sse_stalled_after_s
      reqd (Httpun.Response.create ~headers `OK) in
  let id = "machine-stream-" ^ string_of_int (Sse.fresh_client_id ()) in
  Response.serve ~sw ~release:(fun () -> Sse.unsubscribe_external id) response (fun () ->
    let wake = Eio.Stream.create 1 in
    let wake_mu = Stdlib.Mutex.create () in
    let callback event =
      if invalidates ~machine event then
        Stdlib.Mutex.protect wake_mu (fun () ->
          if Eio.Stream.is_empty wake then Eio.Stream.add wake ())
    in
    (* Install the wake before sampling, including on a fresh connection. A
       newer commit during the read or socket flush keeps the wake pending. *)
    Sse.subscribe_external ~id ~may_read ~callback
      ~observer_instance_id:(Scope.stream_instance owner) ();
    let rec send event sample =
      match Response.send response event with
      | Written -> wait sample
      | Closed | Stalled -> `Finished
    and wait previous =
      Eio.Stream.take wake;
      deliver previous
    and deliver previous =
      if not (current ()) then `Retired
      else
        let since = match previous with
          | Frame mark -> Some mark
          | Initial | Unavailable | No_machine -> None in
        let next = Live.stream_sample ~config machine ~since in
        (* Reading/encoding the publication can yield. Scope and credential
           have to be current at the handoff to the response writer. *)
        if not (authorized ()) then `Retired
        else match next with
          | Ok (Live.Frame { mark; event }) -> send event (Frame mark)
          | Ok Live.Unchanged -> wait previous
          | Ok Live.Superseded ->
              ignore (Eio.Stream.take_nonblocking wake : unit option);
              deliver previous
          | Ok (Live.No_machine event) ->
              if previous = No_machine then wait previous else send event No_machine
          | Error detail ->
              (* The reason goes out when the stream becomes unavailable, not
                 again when its text changes: a missing screen blob names its
                 content hash, so the text differs on every publication. *)
              if previous = Unavailable then wait previous
              else begin
                Log.Server.warn "machine stream %s has no screen to show: %s"
                  (Machine_lane.to_wire machine) detail;
                send (unavailable_because detail) Unavailable
              end
    in
    let rec await_authorization_loss () =
      Eio.Time.sleep clock Server_mcp_transport_http_headers.sse_ping_interval_s;
      if authorized () then await_authorization_loss ()
    in
    let retired () =
      Eio.Fiber.first (fun () -> Scope.await_stream_replaced owner) await_authorization_loss;
      `Retired
    in
    match Eio.Fiber.first (fun () -> deliver Initial) retired with
    | `Finished -> ()
    | `Retired -> ignore (Response.send response unavailable))

let add_routes ~sw ~clock router =
  router |> Server_route.get (Server_route.Token_permission permission) path
    (fun state _actor (request : Httpun.Request.t) reqd ->
      let owner =
        match Httpun.Headers.get_multi request.headers Sse_wire.instance_header with
        | [] -> Ok (Scope.capture_stream ~state)
        | _ :: _ -> Scope.admit_stream ~state request in
      match owner with
      | Error error -> Scope.refuse_stream error reqd
      | Ok owner ->
          let config = Scope.stream_config owner in
          let refuse status detail =
            Server_auth.respond_json_value_with_cors ~status request reqd
              (Server_refusal.json
                 ~code:Server_refusal.Code.(Lane_addon Invalid_machine_stream)
                 detail)
          in
          match Live.live_workspace_precondition ~config (Live.query_fields request) with
          | Error (status, detail) -> refuse (status :> Httpun.Status.t) detail
          | Ok fields ->
              match decode_machine fields with
              | Error detail -> refuse `Bad_request detail
              | Ok machine ->
                (* The route gate bound the request it admitted; this
                   handler's request has lost its credentials. *)
                (match Server_keeper_event_readers.current () with
                 | None -> Server_auth_gate_wrappers.respond_request_authority_missing reqd
                 | Some admission ->
                   serve ~sw ~clock ~state ~owner ~machine
                     ~may_read:(Server_keeper_event_readers.may_read admission) reqd))
