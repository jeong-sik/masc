open Lane_addon_types

type contract = {
  action_tool : string option;
  tool_invocation : tool_invocation;
  exported_tools : string list;
  tool_hooks : tool_hook list;
  max_reply_bytes : int;
  host_requests : bool;
  selected_exact_outputs : string list;
}
type error = Invalid_contract of string | Protocol_failed of string
  | Host_refusal of Lane_addon_call_context.host_refusal
  | Invalid_observation of string | Stopped
type operator_error = Operator_unavailable | Operator_rejected | Operator_outcome_unknown
type ready = {
  client : Agent_core.Mcp.t;
  exported_tools : Mcp_protocol.Mcp_types.tool list;
  tool_hooks : (string * Lane_addon_tool_hooks.t) list;
  action_schema : Yojson.Safe.t option;
  operator_schema : Yojson.Safe.t option;
  observation_effects : (string * Lane_addon_call_context.observation_effect) list;
  gives_tickets : bool;
  explains : bool;
  asks_for_caller_model : bool;
}
type attachment = Awaiting | Initializing of Agent_core.Mcp.t
  | Ready of ready | Retired of Agent_core.Mcp.t option

type t = {
  instance_id : string;
  contract : contract;
  artifact_store : Lane_addon_store.t option;
  input_history : Lane_addon_machine_history.t;
  sampling_broker : Lane_addon_sampling.t option;
  mutable attachment : attachment;
  mutex : Eio.Mutex.t;
}
open Result.Syntax

let message_offload = { Agent_core.Mcp.offload = (fun work ->
  Systhread_host.run ~label:"addon-worker-message" work) }

let compare_tool_hook a b =
  match a, b with
  | Validate_input, Validate_input | Validate_output, Validate_output -> 0
  | Validate_input, Validate_output -> -1
  | Validate_output, Validate_input -> 1

let contract ~action_tool ~tool_invocation ~exported_tools ~tool_hooks ~max_reply_bytes ~host_requests =
  let invalid detail = Error (Invalid_contract detail) in
  let* exported_tools = validate_exported_tools ~action_tool exported_tools
    |> Result.map_error (fun detail -> Invalid_contract detail) in
  let* () = if max_reply_bytes > 0 then Ok () else invalid "max_reply_bytes must be positive" in
  let* () = if List.length tool_hooks = List.length (List.sort_uniq compare_tool_hook tool_hooks)
    then Ok () else invalid "duplicate tool hook" in
  let* () = match tool_invocation, action_tool with
    | Host_context, Some tool when String.equal tool Lane_addon_call_context.tool_name ->
        invalid "caller-context control port cannot also be the action port"
    | (Direct | Host_context), (None | Some _) -> Ok () in
  Ok {action_tool;tool_invocation;exported_tools;tool_hooks;max_reply_bytes;host_requests;
      selected_exact_outputs=[]}
let contract_of_package (package : package) =
  let* base = contract ~action_tool:package.action_tool ~tool_invocation:package.tool_invocation
    ~exported_tools:package.exported_tools ~tool_hooks:package.tool_hooks
    ~max_reply_bytes:(Lane_addon_types.max_reply_bytes package) ~host_requests:(uses_host_requests package) in
  Ok {base with selected_exact_outputs =
    List.map (fun (output : exact_output) -> output.name) package.exact_outputs}

(* A request saved while its Exact output is off could be sent much later.
   Resolve the dependency before publishing the schema used by manual and
   scheduled actions. Observation and private reads stay connected. *)
let select_action_schema contract schema =
  let marker = Lane_action_wire.required_output_marker in
  let* enabled, input = match schema with
    | `Assoc fields when List.mem_assoc marker fields ->
        let* () = Lane_addon_json.unique fields in
        (match List.assoc marker fields with
         | `String name when String.trim name <> "" ->
             Ok (List.mem name contract.selected_exact_outputs, `Assoc (List.remove_assoc marker fields))
         | _ -> Error (marker ^ " requires an Exact output name"))
    | _ -> Ok (true, schema) in
  let* () = Lane_addon_action.validate_schema input in
  Ok (if enabled then Some input else None)

let create ~instance_id ~contract ?artifact_store ?sampling_broker () = {
  instance_id;contract;artifact_store;sampling_broker;
  input_history=Lane_addon_machine_history.create ();
  attachment=Awaiting;
  mutex=Eio.Mutex.create ();
}
let revoked t = match t.attachment with
  | Retired _ -> true | Awaiting | Initializing _ | Ready _ -> false
let revoke t = t.attachment <- (match t.attachment with
  | Awaiting -> Retired None
  | Initializing client -> Retired (Some client)
  | Ready ready -> Retired (Some ready.client)
  | Retired client -> Retired client)
let close t =
  revoke t;
  match t.attachment with
  | Retired client ->
      (try Option.iter Agent_core.Mcp.close client with
       | Eio.Io _ | Unix.Unix_error _ | Sys_error _ -> ())
  | Awaiting | Initializing _ | Ready _ -> ()
let exported_tools t = match t.attachment with
  | Ready ready -> ready.exported_tools | Awaiting | Initializing _ | Retired _ -> []
let action_schema t = match t.attachment with
  | Ready ready -> ready.action_schema | Awaiting | Initializing _ | Retired _ -> None
let operator_schema t = match t.attachment with
  | Ready ready -> ready.operator_schema | Awaiting | Initializing _ | Retired _ -> None
let observation_effect t name = match t.attachment with
  | Ready ready ->
      (match List.assoc_opt name ready.observation_effects with
       | Some declared -> declared
       | None -> Lane_addon_call_context.May_change)
  | Awaiting | Initializing _ | Retired _ -> Lane_addon_call_context.May_change
let ready_for_call t = match t.attachment with
  | Ready ready -> Ok ready
  | Awaiting | Initializing _ -> Error (Host_refusal (Lane_addon_call_context.Unavailable "worker protocol is not ready"))
  | Retired _ -> Error Stopped
let client_for_call t = ready_for_call t |> Result.map (fun ready -> ready.client)
let initialize t client =
  match t.attachment with
  | Initializing _ | Ready _ | Retired (Some _) -> Error (Invalid_contract "worker protocol already has its connection")
  | Retired None -> t.attachment <- Retired (Some client); close t; Error Stopped
  | Awaiting ->
  t.attachment <- Initializing client;
  let result = try
    let protocol_error error = Protocol_failed (Agent_core.Error.to_string error) in
        let* () =
          Agent_core.Mcp.initialize
            ~client_name:(Env_config_runtime.Mcp_client_config.client_name.read ())
            client
            ~client_version:Build_version.current
          |> Result.map_error protocol_error
        in
        let* tools = Agent_core.Mcp.list_tools_full client |> Result.map_error protocol_error in
        if not (List.exists (fun (tool : Mcp_protocol.Mcp_types.tool) ->
            String.equal tool.name "lane_observe") tools) then
          Error (Protocol_failed "package must advertise lane_observe in its initial tools/list page")
        else if revoked t then Error Stopped
        else
          let* action_schema = match t.contract.action_tool with
            | None -> Ok None
            | Some name ->
                (match List.filter (fun (tool : Mcp_protocol.Mcp_types.tool) -> tool.name = name) tools with
                 | [tool] ->
                     select_action_schema t.contract tool.input_schema
                     |> Result.map_error (fun detail -> Protocol_failed detail)
                 | _ -> Error (Protocol_failed "package must advertise exactly one configured action tool")) in
          let* asks_for_caller_model = match t.contract.tool_invocation with
            | Direct -> Ok false
            | Host_context ->
                if t.contract.action_tool = Some Lane_addon_call_context.tool_name then
                  Error (Invalid_contract "caller-context control port cannot also be the action port")
                else match List.filter (fun (tool : Mcp_protocol.Mcp_types.tool) ->
                    String.equal tool.name Lane_addon_call_context.tool_name) tools with
                  | [tool] -> Ok (Lane_addon_call_context.asks_for_caller_model tool.input_schema)
                  | _ -> Error (Protocol_failed "package must advertise exactly one lane_call control tool") in
          let* () = if not t.contract.host_requests then Ok () else
            let advertised_once name=List.length (List.filter (fun (tool:Mcp_protocol.Mcp_types.tool) -> tool.name=name) tools)=1 in
            if advertised_once host_requests_tool && advertised_once host_result_tool then Ok ()
            else Error (Protocol_failed "a package using host requests must advertise lane_host_requests and lane_host_result once each") in
          let* operator_schema = match List.filter (fun (tool : Mcp_protocol.Mcp_types.tool) ->
              tool.name = operator_tool) tools with
            | [] -> Ok None
            | [tool] ->
                let* () = Lane_addon_action.validate_value_schema tool.input_schema
                  |> Result.map_error (fun _ -> Protocol_failed "invalid private operator schema") in
                Ok (Some tool.input_schema)
            | _ -> Error (Protocol_failed "duplicate private operator port") in
          (* Only an explicit schema marker opts into the worker's word on
             which exports leave its observation as it was. Absent or ambiguous
             opt-in declares nothing; a malformed reply refuses Ready. *)
          (* An existing package can already use this name as its action or an
             export. Its declared role wins over the new private handshake. *)
          let module Export_names = Set.Make (String) in
          let export_names = List.fold_left (fun names name -> Export_names.add name names)
            Export_names.empty t.contract.exported_tools in
          let private_ports name = if t.contract.action_tool = Some name || Export_names.mem name export_names then []
            else List.filter (fun (tool:Mcp_protocol.Mcp_types.tool) -> String.equal tool.name name) tools in
          let gives_tickets = match private_ports Lane_addon_call_context.wait_tool with
            | [tool] -> Lane_addon_call_context.supports_wait_tool tool.input_schema
            | [] | _ :: _ :: _ -> false in
          let explains = match private_ports Lane_addon_call_context.explain_tool with
            | [tool] -> Lane_addon_call_context.supports_explain_tool tool.input_schema
            | [] | _ :: _ :: _ -> false in
          let* observation_effects =
            match private_ports Lane_addon_call_context.effects_tool with
            | [tool] when Lane_addon_call_context.supports_effects_tool tool.input_schema ->
                let* reply=Agent_core.Mcp.call_tool_full client ~name:Lane_addon_call_context.effects_tool
                    ~arguments:(`Assoc [])
                  |> Result.map_error (fun _ -> Protocol_failed "observation effect handshake failed") in
                (match reply.is_error,reply.structured_content with
                 | (None|Some false),Some value ->
                     Lane_addon_call_context.effects_of_json
                       ~listed:(List.map (fun (tool:Mcp_protocol.Mcp_types.tool) -> tool.name) tools) value
                     |> Result.map (List.filter (fun (name,_) -> Export_names.mem name export_names))
                     |> Result.map_error (fun detail -> Protocol_failed detail)
                 | Some true,_ | (None|Some false),None ->
                     Error (Protocol_failed "observation effect handshake refused"))
            | _ -> Ok [] in
          let* exported = List.fold_left (fun result name ->
            let* selected = result in
            match List.filter (fun (tool : Mcp_protocol.Mcp_types.tool) -> String.equal tool.name name) tools with
            | [tool] -> Ok (tool :: selected)
            | _ -> Error (Protocol_failed ("package must advertise exactly one exported tool: " ^ name)))
            (Ok []) t.contract.exported_tools in
          let* tool_hooks = List.fold_left (fun result (tool : Mcp_protocol.Mcp_types.tool) ->
            let* checks = result in
            let* hooks = Lane_addon_tool_hooks.prepare ~hooks:t.contract.tool_hooks tool
              |> Result.map_error (fun detail -> Protocol_failed detail) in
            let* () = match t.contract.tool_invocation, Lane_addon_tool_hooks.stored_files hooks with
              | Direct, _ :: _ -> Error (Protocol_failed
                  (tool.name ^ ": a stored file needs invocation = \"host_context\""))
              | Direct, [] | Host_context, ([] | _ :: _) -> Ok () in
            Ok ((tool.name, hooks) :: checks)) (Ok []) exported in
          Ok {client;tool_hooks;action_schema;operator_schema;observation_effects;gives_tickets;explains;asks_for_caller_model;
            exported_tools=List.rev exported}
    with
    | Eio.Cancel.Cancelled _ as exn -> revoke t; raise exn
    | (Eio.Io _ | Unix.Unix_error _ | Sys_error _ | End_of_file | Failure _
      | Invalid_argument _) as exn -> Error (Protocol_failed (Printexc.to_string exn)) in
  match result with
  | Error error -> revoke t; Error error
  | Ok ready -> (match t.attachment with
      | Initializing _ -> t.attachment <- Ready ready; Ok ()
      | Retired _ -> Error Stopped
      | Awaiting | Ready _ -> Error (Invalid_contract "worker initialization state changed"))

(* A call cancelled after it wrote to the worker has an effect nobody will
   learn, so the connection is retired. [reached] says whether it wrote. *)
let protect_call ?(reached = fun () -> true) t work =
  try work () with Eio.Cancel.Cancelled _ as exn -> if reached () then revoke t; raise exn

(* A call that a worker is at. [Goes_on] has the ticket to ask after it with. *)
type turn = Ended of Mcp_protocol.Mcp_types.tool_result | Goes_on of int

(* Only under the RPC mutex. *)
let turn (ready : ready) ~name ~arguments =
  let* reply = Agent_core.Mcp.call_tool_full ready.client ~name ~arguments
    |> Result.map_error Agent_core.Error.to_string in
  if not ready.gives_tickets then Ok (Ended reply)
  else Lane_addon_call_context.ticket_of_reply reply |> Result.map (function
    | None -> Ended reply
    | Some ticket -> Goes_on ticket)

(* The mutex is free before each question after a call that goes on, and it is
   given to whoever has waited longest. So the calls that came meanwhile are
   answered first. [seen] is told of each turn under the mutex. *)
let rec until_ended t ready ~seen = function
  | Ended result -> Ok result
  | Goes_on ticket ->
      let* next = Eio.Mutex.use_ro t.mutex (fun () ->
        if revoked t then Error "Add-on worker is unavailable"
        else turn ready ~name:Lane_addon_call_context.wait_tool
          ~arguments:(Lane_addon_call_context.wait_arguments ticket)
          |> Result.map (fun next -> seen next; next)) in
      until_ended t ready ~seen next

let call_operator ?(on_dispatch = fun () -> ()) t ~admit ~arguments =
  let dispatched = ref false in
  let on_dispatch () = dispatched := true; on_dispatch () in
  protect_call ~reached:(fun () -> !dispatched) t (fun () ->
    (* Raw replies and failures stay on this private path. In particular, do
       not use exported-tool finalizers, on_result or action receipts here. *)
    let unknown () = revoke t; Error Operator_outcome_unknown in
    let after_dispatch work = try work () with
      | Eio.Cancel.Cancelled _ as exn -> raise exn
      (* This privacy boundary deliberately erases even unexpected SDK failure
         text: parser exceptions can embed a worker response containing secrets. *)
      | _ -> unknown () in
    let answered reply = Result.map_error (fun (_ : string) -> revoke t; Operator_outcome_unknown) reply in
    let* ready, first = Eio.Mutex.use_ro t.mutex (fun () ->
      let* ready = ready_for_call t |> Result.map_error (fun _ -> Operator_unavailable) in
      let* schema = Option.to_result ~none:Operator_unavailable ready.operator_schema in
      let* arguments = Lane_addon_action.validate_input ~schema ~name:operator_tool arguments
        |> Result.map_error (fun _ -> Operator_rejected) in
      let* () = admit () in
      let* () = if revoked t then Error Operator_unavailable else Ok () in
      after_dispatch (fun () ->
        on_dispatch ();
        turn ready ~name:operator_tool ~arguments |> answered |> Result.map (fun first -> ready, first))) in
    after_dispatch (fun () ->
      let* result = until_ended t ready ~seen:ignore first |> answered in
      let* () = match t.attachment with
        | Ready current when current == ready -> Ok ()
        | Awaiting | Initializing _ | Ready _ | Retired _ -> Error Operator_outcome_unknown in
      match result.Mcp_protocol.Mcp_types.is_error, result.structured_content with
      | Some true, _ -> unknown ()
      | (Some false | None), Some (`Assoc _ as value) -> Ok value
      | (Some false | None), (Some _ | None) -> unknown ()))

let observe ?(on_dispatch = fun () -> ()) t ~binding ~sources =
  let dispatched = ref false in
  let on_dispatch () = dispatched := true; on_dispatch () in
  protect_call ~reached:(fun () -> !dispatched) t (fun () ->
  if revoked t then Error Stopped
  (* Cancellation must remain possible during an unresponsive request. After
     post-dispatch cancellation this client is retired, so no future request
     can consume a response belonging to the cancelled call. *)
  else Eio.Mutex.use_ro t.mutex (fun () ->
    if revoked t then Error Stopped
    else
      let read () =
      try
        let* client = client_for_call t in
        on_dispatch ();
        let* result = Agent_core.Mcp.call_tool_full client ~name:"lane_observe"
            ~arguments:(`Assoc ([ "binding", binding; "sources", sources ] @
              match t.contract.action_tool with None -> []
              | Some _ -> ["context", Lane_addon_action.context t.instance_id]))
          |> Result.map_error (fun error -> Protocol_failed (Agent_core.Error.to_string error)) in
        if revoked t then Error Stopped
        else match result.Mcp_protocol.Mcp_types.is_error with
          | Some true -> Error (Protocol_failed (Agent_core.Mcp.text_of_tool_result result))
          (* MCP permits omission of isError; only an explicit true reports
             tool failure. Structured observation validation remains required. *)
          | Some false | None ->
              match result.structured_content with
              | None -> Error (Invalid_observation "lane_observe must return structuredContent")
              | Some json ->
                  let* output = Systhread_host.run ~label:"addon-worker-packet-decode" (fun () ->
                    Lane_addon_packet.decode ?store:t.artifact_store json)
                    |> Result.map_error (fun detail -> Invalid_observation detail) in
                  let has_history = List.exists (fun (row : row) -> List.mem_assoc "input_history" row.fields) output.rows in
                  if not has_history then Ok output else
                  let* store = match t.artifact_store with Some store -> Ok store
                    | None -> Error (Invalid_observation "machine history requires an owned artifact store") in
                  let* output = Lane_addon_machine_history.retain t.input_history ~store ~instance_id:t.instance_id
                    ~max_response_bytes:t.contract.max_reply_bytes
                    ~call:(fun ~name ~arguments ->
                      if revoked t then Error "worker stopped during input history transfer"
                      else Agent_core.Mcp.call_tool_full client ~name ~arguments
                        |> Result.map_error Agent_core.Error.to_string) output
                    |> Result.map_error (fun detail -> Invalid_observation detail) in
                  if revoked t then Error Stopped else Ok output
      with
      | (Eio.Io _ | Unix.Unix_error _ | Sys_error _ | End_of_file | Failure _
        | Invalid_argument _) as exn ->
          if revoked t then Error Stopped
          else Error (Protocol_failed (Printexc.to_string exn)) in
      match t.sampling_broker with
      | None -> read ()
      | Some broker -> Lane_addon_sampling.with_observation broker ~binding ~sources
          ~on_error:(fun detail -> Invalid_observation detail) read)
)

(* This call only reports transport success or the package's explicit outcome.
   Once dispatched, errors never establish that the environment was unchanged. *)
let act ?(on_dispatch = fun () -> ()) t ~arguments =
  let dispatched = ref false in
  let on_dispatch () = dispatched := true; on_dispatch () in
  protect_call ~reached:(fun () -> !dispatched) t (fun () ->
  if revoked t then Error Stopped
  else Eio.Mutex.use_ro t.mutex (fun () ->
    if revoked t then Error Stopped
    else try
      let* client = client_for_call t in
      let* name, schema, store = match t.contract.action_tool, action_schema t, t.artifact_store with
        | Some name, Some schema, Some store -> Ok (name, schema, store)
        | _ -> Error (Protocol_failed "worker does not advertise an available action port") in
      let* arguments = Lane_addon_action.validate ~schema ~name arguments
        |> Result.map_error (fun detail -> Protocol_failed detail) in
      on_dispatch ();
      let* result = Agent_core.Mcp.call_tool_full client ~name ~arguments
        |> Result.map_error (fun error -> Protocol_failed (Agent_core.Error.to_string error)) in
      match result.Mcp_protocol.Mcp_types.is_error with
      | Some true -> Error (Protocol_failed (Agent_core.Mcp.text_of_tool_result result))
      | None | Some false ->
          (match result.structured_content with
           | None -> Error (Protocol_failed "action tool must return structuredContent")
           | Some json -> Systhread_host.run ~label:"addon-worker-result-decode" (fun () ->
               Lane_addon_action.decode_result ~store json)
               |> Result.map_error (fun detail -> Protocol_failed detail))
    with
    | (Eio.Io _ | Unix.Unix_error _ | Sys_error _ | End_of_file | Failure _ | Invalid_argument _) as exn ->
        Error (Protocol_failed (Printexc.to_string exn)))
)

type result_finalizer = name:string -> arguments:Yojson.Safe.t ->
  principal:Lane_addon_call_context.principal -> result:Mcp_protocol.Mcp_types.tool_result ->
  (Mcp_protocol.Mcp_types.tool_result, string) result
let call_exported_tool ?(on_result = fun _ -> ()) ?(on_dispatch = fun () -> Ok ())
    ?(finalize_result = fun ~name:_ ~arguments:_ ~principal:_ ~result -> Ok result)
    ?(stored_files = Lane_addon_stored_file.no_reader)
    ?authorize ?(principal = Lane_addon_call_context.Anonymous) ?model t ~name ~arguments =
  (* A call cancelled while it waits for the RPC mutex, or in its mediation
     before its first RPC, wrote nothing, and the session stays as it was. *)
  let dispatched = ref false in
  protect_call ~reached:(fun () -> !dispatched) t (fun () ->
  if revoked t then Error Stopped
  else
      let* ready = ready_for_call t in
      let* () = if List.exists (fun (tool : Mcp_protocol.Mcp_types.tool) ->
          String.equal tool.name name) ready.exported_tools then Ok ()
        else Error (Protocol_failed "tool is not exported by this worker") in
      let* hooks = match List.assoc_opt name ready.tool_hooks with
        | Some hooks -> Ok hooks
        | None -> Error (Protocol_failed "exported tool middleware is unavailable") in
      let* () = Lane_addon_tool_hooks.before_call hooks arguments
        |> Result.map_error (fun detail -> Host_refusal (Lane_addon_call_context.Rejected detail)) in
      (* Outside the RPC mutex: no other call waits until this file is read. *)
      let* files = stored_files ~principal (Lane_addon_tool_hooks.stored_files hooks) arguments
        |> Result.map_error (fun refusal -> Host_refusal refusal) in
      let call ~check ~name ~arguments =
        let module Call = Lane_addon_call_context in
        let seen = function Ended result -> on_result result | Goes_on _ -> () in
        let* first = Eio.Mutex.use_ro t.mutex (fun () ->
          (* A station can be occupied by another recording. Admission
             observed before that wait cannot authorize a later write. *)
          let* () = match check with
            | None -> Ok ()
            | Some recheck ->
              (match recheck () with
               | Ok () -> Ok ()
               | Error why -> Error (Call.Host_refusal why)
               | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
               | exception _ ->
                 Error (Call.Host_refusal (Unavailable "dispatch authority unavailable"))) in
          if revoked t then
            (* Cleanup can win the race for the final reply before the next
               waiter takes the mutex. A waiter that has written nothing
               still has a definite refusal. *)
            (match check with
             | None when !dispatched -> Error (Call.Transport_error "Add-on worker is unavailable")
             | None | Some _ -> Error (Call.Host_refusal (Unavailable "Add-on worker is unavailable")))
          else
            let* () = on_dispatch () |> Result.map_error (fun reason -> Call.Host_refusal reason) in
            dispatched := true;
            turn ready ~name ~arguments
            |> Result.map (fun first -> seen first; first)
            |> Result.map_error (fun detail -> Call.Transport_error detail)) in
        until_ended t ready ~seen first
        |> Result.map_error (fun detail -> Call.Transport_error detail) in
      try
        let* result = Lane_addon_worker_invocation.run ~invocation:t.contract.tool_invocation
          ~authorize ~principal ~model:(if ready.asks_for_caller_model then model else None) ~files
          ~name ~arguments ~call
        |> Result.map_error (function
          | Lane_addon_call_context.Host_refusal refusal -> Host_refusal refusal
          | Transport_error detail -> Protocol_failed detail) in
        let* result = (try finalize_result ~name ~arguments ~principal ~result with
          | Eio.Cancel.Cancelled _ as cancelled -> raise cancelled
          | exn -> Error (Printexc.to_string exn))
          |> Result.map_error (fun detail ->
            Protocol_failed ("tool result finalization failed after dispatch: " ^ detail)) in
        let* () = Lane_addon_tool_hooks.after_call hooks result
          |> Result.map_error (fun detail -> Protocol_failed ("tool result rejected after dispatch: " ^ detail)) in
        Ok result
      with
      | (Eio.Io _ | Unix.Unix_error _ | Sys_error _ | End_of_file | Failure _ | Invalid_argument _) as exn ->
          Error (Protocol_failed (Printexc.to_string exn)))

let call_private_tool ?(on_dispatch = fun () -> ()) ?(refused = fun why -> Protocol_failed why) t ~name ~arguments =
  let dispatched = ref false in
  let on_dispatch () = dispatched := true; on_dispatch () in
  protect_call ~reached:(fun () -> !dispatched) t (fun () ->
  Eio.Mutex.use_ro t.mutex (fun () ->
    let* ready=ready_for_call t in
    try
      on_dispatch ();
      let* result=Agent_core.Mcp.call_tool_full ready.client ~name ~arguments
        |> Result.map_error (fun error -> Protocol_failed (Agent_core.Error.to_string error)) in
      match result.Mcp_protocol.Mcp_types.is_error with
      | Some true -> Error (refused (Agent_core.Mcp.text_of_tool_result result))
      | None|Some false -> Option.to_result ~none:(Protocol_failed (name ^ " must return structuredContent")) result.structured_content
    with
    | (Eio.Io _|Unix.Unix_error _|Sys_error _|End_of_file|Failure _|Invalid_argument _) as exn ->
        Error (Protocol_failed (Printexc.to_string exn))))
let call_host_tool ?on_dispatch t ~name ~arguments =
  if t.contract.host_requests then call_private_tool ?on_dispatch t ~name ~arguments
  else Error (Protocol_failed "worker contract has no host request ports")
let host_requests ?on_dispatch t ~after =
  call_host_tool ?on_dispatch t ~name:host_requests_tool ~arguments:(Lane_addon_host_request.listing_arguments ~after)
let host_result ?on_dispatch t ~arguments = call_host_tool ?on_dispatch t ~name:host_result_tool ~arguments
let explain ?on_dispatch t ~principal ~name ~arguments =
  let module Call = Lane_addon_call_context in
  let* ready = ready_for_call t in
  if not ready.explains then Ok None
  else
    let refused why = Host_refusal (Call.Rejected why) in
    let* told = call_private_tool ?on_dispatch ~refused t ~name:Call.explain_tool
      ~arguments:(Call.to_json ~tool:name ~arguments ~principal) in
    Call.explained_of_json told
    |> Result.map Option.some
    |> Result.map_error (fun detail -> Protocol_failed detail)
