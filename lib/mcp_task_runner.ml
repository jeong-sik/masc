module S = Mcp_task_store

type task_request =
  | Not_requested
  | Requested
  | Invalid of string

let task_request_of_params params =
  match params with
  | Some (`Assoc fields) ->
    (match List.filter (fun (key, _) -> String.equal key "task") fields with
     | [] -> Not_requested
     | [ (_, `Assoc _) ] -> Requested
     | [ (_, (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _)) ] ->
       Invalid "params.task must be an object"
     | _ :: _ :: _ -> Invalid "params.task appears more than once")
  | Some (`Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _) | None ->
    Not_requested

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
  | Error (S.Already_terminal _) ->
    (* Cancelled while it ran: the cancellation stands, the result drops. *)
    ()
  | Error
      ((S.Invalid_task_id _ | S.Not_found _ | S.Storage_failed _ | S.Corrupt_record _) as e) ->
    Log.Mcp.warn "MCP task %s outcome not recorded: %s" task_id
      (S.error_to_string e)

let start ?(on_settled = fun () -> ()) ~sw ~base_path ~owner ~tool_name ~now ~id run =
  Eio.Switch.check sw;
  match S.create ~base_path ~owner ~tool_name ~now:(now ()) with
  | Error e ->
    (* Internal_error: the request was valid; the server could not persist
       the task, so it hands out no id and runs nothing. *)
    `Assoc
      [ "jsonrpc", `String "2.0"
      ; "id", id
      ; ( "error"
        , `Assoc
            [ "code", `Int (Mcp_error_code.to_wire_code Mcp_error_code.Internal_error)
            ; "message", `String (S.error_to_string e)
            ] )
      ]
  | Ok record ->
    let task_id = record.task_id in
    let settle status =
      Eio.Cancel.protect (fun () ->
        record_outcome ~base_path ~task_id ~now status)
    in
    (match Eio.Switch.get_error sw with
     | Some exn ->
       settle S.Cancelled;
       raise exn
     | None ->
       Eio.Fiber.fork ~sw (fun () ->
         match
           Eio.Fiber.yield ();
           Eio.Switch.run run
         with
         | response ->
           settle (status_of_response response);
           on_settled ()
         | exception Eio.Cancel.Cancelled _ -> settle S.Cancelled
         | exception exn ->
           let status =
             internal_failure
               (Printf.sprintf "tool call raised %s" (Printexc.to_string exn))
           in
           settle status;
           on_settled ()));
    `Assoc
      [ "jsonrpc", `String "2.0"
      ; "id", id
      ; "result", `Assoc [ "task", S.to_task_json record ]
      ]
