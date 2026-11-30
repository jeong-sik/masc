module S = Mcp_task_store

type method_ =
  | Get
  | Result
  | Cancel
  | List

let method_of_string = function
  | "tasks/get" -> Some Get
  | "tasks/result" -> Some Result
  | "tasks/cancel" -> Some Cancel
  | "tasks/list" -> Some List
  | _ -> None

let related_task_meta_key = "io.modelcontextprotocol/related-task"

let response ~id result =
  `Assoc [ "jsonrpc", `String "2.0"; "id", id; "result", result ]

let error_with_wire_code ~id code message =
  `Assoc
    [ "jsonrpc", `String "2.0"
    ; "id", id
    ; "error", `Assoc [ "code", `Int code; "message", `String message ]
    ]

let error ~id code message =
  error_with_wire_code ~id (Mcp_error_code.to_wire_code code) message

let store_error ~id (e : S.error) =
  let message = S.error_to_string e in
  match e with
  | S.Invalid_task_id _ | S.Not_found _ | S.Already_terminal _ ->
    error ~id Mcp_error_code.Invalid_params message
  | S.Storage_failed _ | S.Corrupt_record _ ->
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

let list_params_ok params =
  match params with
  | None -> Ok ()
  | Some (`Assoc fields) ->
    (match List.assoc_opt "cursor" fields with
     | None | Some `Null -> Ok ()
     | Some _ -> Error "tasks/list returns every task in one page; cursor is not accepted")
  | Some _ -> Error "params must be an object"

let with_related_task ~task_id result =
  let meta_entry = related_task_meta_key, `Assoc [ "taskId", `String task_id ] in
  match result with
  | `Assoc fields ->
    let meta =
      match List.assoc_opt "_meta" fields with
      | Some (`Assoc meta) ->
        `Assoc (meta_entry :: List.remove_assoc related_task_meta_key meta)
      | Some _ | None -> `Assoc [ meta_entry ]
    in
    `Assoc (("_meta", meta) :: List.remove_assoc "_meta" fields)
  | other -> other

let rec await_result ~base_path ~owner ~wait ~id task_id =
  match S.get ~base_path ~owner task_id with
  | Error e -> store_error ~id e
  | Ok record ->
    (match S.result_view record with
     | S.Result_ready result -> response ~id (with_related_task ~task_id result)
     | S.Result_error { code; message } -> error_with_wire_code ~id code message
     | S.Result_cancelled ->
       error ~id Mcp_error_code.Invalid_params
         (Printf.sprintf "MCP task %s was cancelled; it has no result" task_id)
     | S.Result_pending (S.Working | S.Input_required) ->
       wait ~ms:record.poll_interval_ms;
       await_result ~base_path ~owner ~wait ~id task_id
     | S.Result_pending (S.Completed _ | S.Failed _ | S.Cancelled) ->
       (* result_view never reports a terminal status as pending. *)
       error ~id Mcp_error_code.Internal_error
         (Printf.sprintf "MCP task %s reported a terminal status as pending" task_id))

let with_task_id ~id params f =
  match task_id_param params with
  | Error message -> error ~id Mcp_error_code.Invalid_params message
  | Ok task_id -> f task_id

let task_response ~id = function
  | Ok record -> response ~id (S.to_task_json record)
  | Error e -> store_error ~id e

let handle ~base_path ~owner ~now ~wait ~id method_ params =
  match method_ with
  | Get ->
    with_task_id ~id params (fun task_id ->
      task_response ~id (S.get ~base_path ~owner task_id))
  | Cancel ->
    with_task_id ~id params (fun task_id ->
      task_response ~id (S.cancel ~base_path ~owner ~task_id ~now:(now ())))
  | Result ->
    with_task_id ~id params (fun task_id ->
      await_result ~base_path ~owner ~wait ~id task_id)
  | List ->
    (match list_params_ok params with
     | Error message -> error ~id Mcp_error_code.Invalid_params message
     | Ok () ->
       (match S.list ~base_path ~owner with
        | Error e -> store_error ~id e
        | Ok records ->
          response ~id (`Assoc [ "tasks", `List (List.map S.to_task_json records) ])))
