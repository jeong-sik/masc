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

exception Caller_left

type outcome =
  | Returned of Yojson.Safe.t
  | Raised of exn * Printexc.raw_backtrace

let status_of_outcome = function
  | Returned response -> status_of_response response
  | Raised (Eio.Cancel.Cancelled _, _) -> S.interrupted
  | Raised (exn, _) ->
    internal_failure (Printf.sprintf "tool call raised %s" (Printexc.to_string exn))

(* Persist a [Working] record and leave a fiber behind that writes the outcome.
   That fiber holds the task's work lock from before the id is known here until
   after the outcome was written, or could not be. *)
let hand_out ~sw ~base_path ~owner ~tool_name ~now finished =
  Eio.Switch.check sw;
  let created, set_created = Eio.Promise.create () in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    Eio.Switch.run (fun lock_sw ->
      match S.create ~sw:lock_sw ~base_path ~owner ~tool_name ~now:(now ()) with
      | exception exn -> Eio.Promise.resolve_error set_created exn
      | Error _ as refused -> Eio.Promise.resolve_ok set_created refused
      | Ok record as accepted ->
        Eio.Promise.resolve_ok set_created accepted;
        (* A shutdown cancels the work too, so this wait ends with it. *)
        Eio.Cancel.protect (fun () ->
          record_outcome ~base_path ~task_id:record.task_id ~now
            (status_of_outcome (Eio.Promise.await finished))));
    `Stop_daemon);
  (* The fiber above is already running and always resolves this. *)
  match Eio.Cancel.protect (fun () -> Eio.Promise.await created) with
  | Ok (Ok record) -> Some record
  | Ok (Error e) ->
    Log.Mcp.warn "MCP task for %s not created, answering when the call ends: %s" tool_name
      (S.error_to_string e);
    None
  | Error exn ->
    Log.Mcp.warn "MCP task for %s not created, answering when the call ends: %s" tool_name
      (Printexc.to_string exn);
    None

type stop_state =
  | Not_started
  | Running of (unit -> unit)
  | Caller_cancelled
  | Stopped

let answer ~sw ~clock ~within ~base_path ~owner ~tool_name ~now ~id work =
  Eio.Switch.check sw;
  Eio.Fiber.check ();
  let finished, finish = Eio.Promise.create () in
  let stop_state = ref Not_started in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let outcome =
      try
        match !stop_state with
        | Caller_cancelled | Stopped ->
          raise (Eio.Cancel.Cancelled Caller_left)
        | Not_started | Running _ ->
          let response =
            Eio.Cancel.sub (fun context ->
              let cancel () = Eio.Cancel.cancel context Caller_left in
              match !stop_state with
              | Caller_cancelled | Stopped ->
                raise (Eio.Cancel.Cancelled Caller_left)
              | Not_started | Running _ ->
                stop_state := Running cancel;
                (* A context that has ended cannot be cancelled. *)
                Fun.protect
                  ~finally:(fun () ->
                    match !stop_state with
                    | Running _ -> stop_state := Stopped
                    | Not_started | Caller_cancelled | Stopped -> ())
                  (fun () ->
                    match !stop_state with
                    | Caller_cancelled | Stopped ->
                      raise (Eio.Cancel.Cancelled Caller_left)
                    | Not_started | Running _ -> work ()))
          in
          Returned response
      with
      | exn -> Raised (exn, Printexc.get_raw_backtrace ())
    in
    Eio.Promise.resolve finish outcome;
    `Stop_daemon);
  let answer_of = function
    | Returned response -> response
    | Raised (exn, backtrace) -> Printexc.raise_with_backtrace exn backtrace
  in
  let wait () = answer_of (Eio.Promise.await finished) in
  try
    Eio.Fiber.first
      (fun () -> ignore (Eio.Promise.await finished))
      (fun () -> Eio.Time.sleep clock within);
    if Eio.Promise.is_resolved finished
    then wait ()
    else (
      match hand_out ~sw ~base_path ~owner ~tool_name ~now finished with
      | None -> wait ()
      | Some record ->
        (* Nobody has the id yet, so a caller that left meanwhile still stops
           the work. *)
        Eio.Fiber.check ();
        Mcp_transport_protocol.make_response ~id
          (`Assoc (("resultType", `String "task") :: S.task_fields record)))
  with
  | Eio.Cancel.Cancelled _ as cancelled ->
    let backtrace = Printexc.get_raw_backtrace () in
    (match !stop_state with
     | Not_started -> stop_state := Caller_cancelled
     | Running cancel ->
       stop_state := Caller_cancelled;
       cancel ()
     | Caller_cancelled | Stopped -> ());
    (* The caller must not return while its call still runs. *)
    Eio.Cancel.protect (fun () -> ignore (Eio.Promise.await finished));
    Printexc.raise_with_backtrace cancelled backtrace
