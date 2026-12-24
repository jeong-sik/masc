module S = Mcp_task_store
module Protocol = Mcp_transport_protocol

type method_ =
  | Get
  | Update
  | Cancel

let method_of_string = function
  | "tasks/get" -> Some Get
  | "tasks/update" -> Some Update
  | "tasks/cancel" -> Some Cancel
  | _ -> None

let extension_id = "io.modelcontextprotocol/tasks"

let error ?data ~id code message =
  Protocol.make_error ?data ~id (Mcp_error_code.to_wire_code code) message

let missing_extension ~id =
  error ~id Mcp_error_code.Missing_required_client_capability
    (Printf.sprintf "tasks/* needs the client capability extensions.%s" extension_id)
    ~data:
      (`Assoc
          [ ( "requiredCapabilities"
            , `Assoc [ "extensions", `Assoc [ extension_id, `Assoc [] ] ] )
          ])

let store_error ~id (e : S.error) =
  let message = S.error_to_string e in
  match e with
  | S.Invalid_task_id _ | S.Not_found _ -> error ~id Mcp_error_code.Invalid_params message
  | S.Already_terminal _ | S.Storage_failed _ | S.Corrupt_record _ ->
    (* Internal_error: the request was well formed and names a task this
       caller may read; the server's own record could not be written or
       read back. No narrower code in the closed set describes that. *)
    error ~id Mcp_error_code.Internal_error message

let task_id_param params =
  match params with
  | Some (`Assoc fields) ->
    (match List.assoc_opt "taskId" fields with
     | Some (`String task_id) -> Ok task_id
     | Some _ | None -> Error "params.taskId must be a string")
  | Some _ | None -> Error "params must be an object with taskId"

let acknowledged ~id = Protocol.make_response ~id (`Assoc [])

let answer ~base_path ~owner ~now ~id method_ task_id =
  match method_ with
  | Get ->
    (match S.poll ~base_path ~owner ~now:(now ()) task_id with
     | Ok record -> Protocol.make_response ~id (`Assoc (S.task_fields record))
     | Error e -> store_error ~id e)
  | Update ->
    (* No task here ever waits for input, so no key in [inputResponses] is
       outstanding, and the extension has a server ignore those. *)
    (match S.get ~base_path ~owner task_id with
     | Ok _ -> acknowledged ~id
     | Error e -> store_error ~id e)
  | Cancel ->
    (match S.request_cancel ~base_path ~owner ~task_id ~now:(now ()) with
     | Ok _ | Error (S.Already_terminal _) -> acknowledged ~id
     | Error ((S.Invalid_task_id _ | S.Not_found _ | S.Storage_failed _ | S.Corrupt_record _) as e)
       -> store_error ~id e)

let handle ~base_path ~owner ~now ~id method_ params =
  if not (Protocol.request_declares_extension extension_id params) then missing_extension ~id
  else
    match task_id_param params with
    | Error message -> error ~id Mcp_error_code.Invalid_params message
    | Ok task_id -> answer ~base_path ~owner ~now ~id method_ task_id
