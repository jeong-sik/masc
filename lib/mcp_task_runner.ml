module S = Mcp_task_store

let internal_failure message =
  S.Failed
    { code = Mcp_error_code.to_wire_code Mcp_error_code.Internal_error; message }

let status_of_response response =
  match response with
  | `Assoc fields ->
    (match List.assoc_opt "result" fields, List.assoc_opt "error" fields with
     | Some result, None -> S.Completed result
     | None, Some (`Assoc error) ->
       (match List.assoc_opt "code" error, List.assoc_opt "message" error with
        | Some (`Int code), Some (`String message) -> S.Failed { code; message }
        | Some (`Int code), (Some _ | None) ->
          S.Failed { code; message = "tool call failed without a message" }
        | (Some _ | None), (Some _ | None) ->
          internal_failure "tool call error carried no integer code")
     | None, Some _ -> internal_failure "tool call error was not an object"
     | Some _, Some _ -> internal_failure "tool call response held both result and error"
     | None, None -> internal_failure "tool call response held neither result nor error")
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
    internal_failure "tool call response was not an object"

let record_outcome ~base_path ~task_id ~now status =
  match S.transition ~base_path ~task_id ~now:(now ()) status with
  | Ok _ -> ()
  | Error e ->
    Log.Mcp.warn "MCP task %s outcome not recorded: %s" task_id
      (S.error_to_string e)

let start ?(on_settled = fun () -> ()) ~sw ~base_path ~owner ~tool_name ~now ~id run =
  Eio.Switch.check sw;
  let created, set_created = Eio.Promise.create () in
  let work () =
    (* This switch holds the task's work lock: from before the id is handed out
       until after the outcome was written, or could not be. *)
    Eio.Switch.run @@ fun lock_sw ->
    match S.create ~sw:lock_sw ~base_path ~owner ~tool_name ~now:(now ()) with
    | exception exn ->
      Eio.Promise.resolve_error set_created exn;
      `Not_started
    | Error _ as refused ->
      Eio.Promise.resolve_ok set_created refused;
      `Not_started
    | Ok record as accepted ->
      Eio.Promise.resolve_ok set_created accepted;
      let settle status =
        Eio.Cancel.protect (fun () ->
          record_outcome ~base_path ~task_id:record.task_id ~now status)
      in
      (match
         Eio.Fiber.yield ();
         Eio.Switch.run run
       with
       | response ->
         settle (status_of_response response);
         `Settled
       | exception Eio.Cancel.Cancelled _ ->
         settle S.interrupted;
         `Interrupted
       | exception exn ->
         settle
           (internal_failure
              (Printf.sprintf "tool call raised %s" (Printexc.to_string exn)));
         `Settled)
  in
  Eio.Fiber.fork ~sw (fun () ->
    match work () with
    | `Settled -> on_settled ()
    | `Interrupted | `Not_started -> ());
  (* The fiber above is already running and always resolves this. *)
  match Eio.Cancel.protect (fun () -> Eio.Promise.await_exn created) with
  | Error e ->
    (* Internal_error: the request was valid; the server could not persist
       the task, so it hands out no id and runs nothing. *)
    Mcp_transport_protocol.make_error ~id
      (Mcp_error_code.to_wire_code Mcp_error_code.Internal_error)
      (S.error_to_string e)
  | Ok record ->
    Mcp_transport_protocol.make_response ~id
      (`Assoc (("resultType", `String "task") :: S.task_fields record))
