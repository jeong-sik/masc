type answer =
  | Refused of string
  | Last of string
  | Until_change of
      { frame : string
      ; next_change_at : float option
      }

let observation_dataset =
  Workspace_dataset_event.dataset_name
    (Workspace_dataset_event.Dashboard_observation { topic = `Logs; scope = `Workspace })
;;

let concerns ~topics (event : Sse.external_event) =
  Safe_ops.json_string_opt "type" event.ext_payload = Some Workspace_dataset_event.event_type
  && Safe_ops.json_string_opt "dataset" event.ext_payload = Some observation_dataset
  &&
  match Sse_event.dashboard_observation_changed_payload_of_json event.ext_payload with
  | Error _ -> false
  | Ok payload -> List.mem payload.topic topics
;;

let subscription_prefix path = path ^ "#"

(* The response cancels the producer once it is closed, so the loop below
   never asks whether anybody still reads. *)
let serve ~sw ~clock ~path ~topics ~may_read ~read reqd =
  let output =
    Server_sse_response.respond ~sw ~clock
      ~stalled_after_s:Server_mcp_transport_http_headers.sse_stalled_after_s
      ~flush_headers_immediately:true reqd
      (Httpun.Response.create ~headers:(Server_observer_instance.response_headers ()) `OK)
  in
  let id = subscription_prefix path ^ Random_id.uuid_v7 () in
  let send frame =
    match Server_sse_response.send output frame with
    | Written -> true
    | Closed | Stalled -> false
  in
  Server_sse_response.serve ~sw ~release:(fun () -> Sse.unsubscribe_external id) output
    (fun () ->
      let changes = Change_signal.create () in
      (* Subscribed before the first read: a change during a read, or while its
         frame is sent, is read again. *)
      Sse.subscribe_external ~id ~may_read
        ~callback:(fun event -> if concerns ~topics event then Change_signal.announce changes)
        ();
      let wait_for_a_change next_change_at =
        match next_change_at with
        | None -> Change_signal.await changes
        | Some at ->
          Eio.Fiber.first
            (fun () -> Change_signal.await changes)
            (fun () -> Eio.Time.sleep clock (Float.max 0.0 (at -. Time_compat.now ())))
      in
      let rec deliver () =
        match read () with
        | Refused detail ->
          ignore
            (send (Sse_wire.format_event_yojson (`Assoc [ "error", `String detail ])) : bool)
        | Last frame -> ignore (send frame : bool)
        | Until_change { frame; next_change_at } ->
          if send frame then (
            wait_for_a_change next_change_at;
            deliver ())
      in
      deliver ())
;;

let add_route ~sw ~clock ~path ~topics ~request ~reader router =
  router
  |> Server_route.get Server_route.Read_auth path (fun state req reqd ->
    Http_server_eio.Response.with_scoped_headers
      (Http_server_eio.Response.scoped_headers () @ Server_auth.public_read_cors_headers req)
      (fun () ->
        match request req with
        | Error detail ->
          Http_server_eio.Response.json_value ~status:`Bad_request
            (`Assoc [ "error", `String detail ]) reqd
        | Ok request ->
          (match Server_observer_instance.admit req with
           | Error refusal -> Server_observer_instance.refuse refusal reqd
           | Ok () ->
             (match Server_keeper_event_readers.current () with
              | None -> Server_auth_gate_wrappers.respond_request_authority_missing reqd
              | Some admission ->
                serve ~sw ~clock ~path ~topics
                  ~may_read:(Server_keeper_event_readers.may_read admission)
                  ~read:(reader ~config:(Mcp_server.workspace_config state) request)
                  reqd))))
;;
