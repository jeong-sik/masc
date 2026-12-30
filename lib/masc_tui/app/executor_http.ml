open Masc_tui_net
open Masc_tui_protocol
open Masc_tui_store

let msg_error_of_http = function
  | Http_client.Transport err -> Msg.Transport err
  | Http_client.Workspace_mismatch
      {
        expected_instance;
        observed_instance;
        observed_workspace_sha256;
        message;
      } ->
      Msg.Workspace_mismatch
        {
          expected_instance;
          observed_instance;
          observed_workspace_sha256;
          message;
        }
  | Http_client.Http_error { status; body; api_error; _ } ->
      Msg.Http_error { status; body; api_error }
  | Http_client.Decode_error msg -> Msg.Decode_error msg

let worker_decode_threshold_bytes = 4096

let run_cpu_if_large t ~name ~bytes work =
  if bytes > worker_decode_threshold_bytes then
    Worker_pool.submit_cpu t.Executor_state.worker ~name work
  else work ()

let is_graphql_path path =
  String.equal path "/graphql" || String.starts_with ~prefix:"/graphql?" path

let graphql_forbidden_error_of_json (json : Yojson.Safe.t) : string option =
  match json with
  | `Assoc fields -> (
      match List.assoc_opt "errors" fields with
      | Some (`List items) ->
          List.find_map
            (function
              | `Assoc err_fields -> (
                  match List.assoc_opt "extensions" err_fields with
                  | Some (`Assoc ext_fields) -> (
                      match List.assoc_opt "code" ext_fields with
                      | Some (`String "FORBIDDEN") -> (
                          match List.assoc_opt "message" err_fields with
                          | Some (`String msg) -> Some msg
                          | Some
                              ( `Assoc _ | `Bool _ | `Float _ | `Int _
                              | `Intlit _ | `List _ | `Null )
                          | None ->
                              Some "")
                      | Some
                          ( `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _
                          | `List _ | `Null | `String _ )
                      | None ->
                          None)
                  | Some
                      ( `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _
                      | `Null | `String _ )
                  | None ->
                      None)
              | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null
              | `String _ ->
                  None)
            items
      | Some
          ( `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `Null
          | `String _ )
      | None ->
          None)
  | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
      None

let decode_raw_json_body ?(is_graphql = false) ~decode raw_body =
  match Wire_common.parse_response_json raw_body with
  | Error message -> Error (Msg.Decode_error message)
  | Ok json -> (
      match
        if is_graphql then graphql_forbidden_error_of_json json else None
      with
      | Some message ->
          Error
            (Msg.Http_error
               { status = 403; body = message; api_error = None })
      | None -> (
          match decode json with
          | Ok v -> Ok v
          | Error msg -> Error (Msg.Decode_error msg)
          | exception (Eio.Cancel.Cancelled _ as ex) -> raise ex
          | exception ex -> Error (Msg.Decode_error (Printexc.to_string ex))))

let decode_raw_json ?(is_graphql = false) t ~decode raw_body =
  let work () = decode_raw_json_body ~is_graphql ~decode raw_body in
  run_cpu_if_large t ~name:"tui_json_decode" ~bytes:(String.length raw_body) work

let fetch_and_decode_get_with_endpoint ~timeout_sec t ep ~path ~decode =
  match Http_client.get_raw ~io:t.Executor_state.io ~clock:t.Executor_state.clock ~timeout_sec ep ~path with
  | Error err -> Error (msg_error_of_http err)
  | Ok raw ->
      decode_raw_json ~is_graphql:(is_graphql_path path) t ~decode raw

let fetch_startup_probe ~timeout_sec t ep ~path ~decode =
  match Http_client.get_raw ~io:t.Executor_state.io ~clock:t.Executor_state.clock ~timeout_sec ep ~path with
  | Error err ->
      let retry_after_s =
        match err with
        | Http_client.Http_error { retry_after_s; _ } -> retry_after_s
        | Http_client.Transport _ | Http_client.Workspace_mismatch _ | Http_client.Decode_error _ ->
            None
      in
      Error (Msg.startup_probe_error ?retry_after_s (msg_error_of_http err))
  | Ok raw ->
      Result.map_error (fun err -> Msg.startup_probe_error err) (decode_raw_json t ~decode raw)

let fetch_and_decode_get ~timeout_sec t ~path ~decode =
  fetch_and_decode_get_with_endpoint ~timeout_sec t (Executor_state.current_endpoint t)
    ~path ~decode

(* A POST with the wait {!Cmd.wait_for_post} gives it: a window, or none when
   the server answers at the end of the work the POST started. *)
let post_response_for ~wait t ?extra_headers ~body ep ~path =
  match wait with
  | Cmd.Within timeout_sec ->
      Http_client.post_response ~io:t.Executor_state.io ~clock:t.Executor_state.clock ~timeout_sec
        ?extra_headers ~content_type:"application/json" ~body ep ~path
  | Cmd.Until_answer ->
      Http_client.post_response_until_answer ~io:t.Executor_state.io ~clock:t.Executor_state.clock
        ?extra_headers ~content_type:"application/json" ~body ep ~path

let post_raw_for ~wait t ~body ep ~path =
  match post_response_for ~wait t ~body ep ~path with
  | Ok response -> Ok response.body
  | Error err -> Error err

let post_login_control ~wait t ~path ~body ~login_id control =
  let ep = Executor_state.current_endpoint t in
  match post_response_for ~wait t ~body:(Yojson.Safe.to_string body) ep ~path with
  | Error err -> Error (msg_error_of_http err)
  | Ok response ->
      let decode = Wire_setup_login.decode_control ~login_id control ~status:response.status in
      decode_raw_json t ~decode response.body

let post_and_decode ?expected_status ~wait t ~path ~body ~decode =
  let ep = Executor_state.current_endpoint t in
  let body_str = Yojson.Safe.to_string body in
  match post_response_for ~wait t ~body:body_str ep ~path with
  | Error err -> Error (msg_error_of_http err)
  | Ok response ->
      match expected_status with
      | Some status when not (Int.equal status response.status) ->
          Error (Msg.Decode_error "Unexpected HTTP status for this operation")
      | None | Some _ ->
          decode_raw_json ~is_graphql:(is_graphql_path path) t ~decode response.body

(* A refusal is an answer: its body says what was wrong. *)
let post_with_refusals ~wait t ~path ~body ~decode ~refusal =
  let ep = Executor_state.current_endpoint t in
  match post_raw_for ~wait t ~body:(Yojson.Safe.to_string body) ep ~path with
  | Ok raw -> decode_raw_json t ~decode raw
  | Error (Http_client.Http_error { status; body = declined; _ } as err) -> (
      let answer =
        Option.map (fun decode -> decode_raw_json t ~decode declined) (refusal status)
      in
      match answer with
      | Some (Ok _ as answer) -> answer
      | Some (Error _) | None -> Error (msg_error_of_http err))
  | Error
      (( Http_client.Transport _ | Http_client.Workspace_mismatch _
       | Http_client.Decode_error _ ) as err) ->
      Error (msg_error_of_http err)

let post_mcp_and_decode ~wait t ~method_ ~tool_name ~path ~body ~decode =
  let ep = Executor_state.current_endpoint t in
  let body_str = Yojson.Safe.to_string body in
  let extra_headers = Wire_mcp_tools.mcp_headers ~method_ ?tool_name () in
  match post_response_for ~wait t ~extra_headers ~body:body_str ep ~path with
  | Error err -> Error (msg_error_of_http err)
  | Ok response ->
      run_cpu_if_large t ~name:"tui_mcp_decode" ~bytes:(String.length response.body)
        (fun () ->
          let id = Yojson.Safe.Util.member "id" body in
          Result.bind
            (Mcp_transport_protocol.decode_http_response ~id ~headers:response.headers response.body)
            (fun json ->
              Result.bind (Wire_common.validate_response_json json) (fun () -> decode json))
          |> Result.map_error (fun msg -> Msg.Decode_error msg))

(* Some older endpoints return their resource directly. Even there the
   answer must be a nonempty object and cannot report a failure. *)
let decode_post_ack = function
  | `Assoc (_ :: _ as fields) as json ->
      let field key = List.assoc_opt key fields in
      let error_value key =
        match field key with
        | None | Some `Null -> None
        | Some (`String value) when String.trim value = "" -> None
        | Some value -> Some value
      in
      let message key =
        match error_value key with
        | Some (`String value) -> Some (String.trim value)
        | _ -> None
      in
      let result =
        if List.mem_assoc "ok" fields then Wire_common.require_write_ok json
        else if Option.is_some (error_value "error")
                || Option.is_some (error_value "error_code")
                || (List.mem_assoc "success" fields && field "success" <> Some (`Bool true))
        then Error "operation not acknowledged"
        else Ok ()
      in
      Result.map_error (fun fallback ->
        match message "error_code", message "error", message "projection" with
        | Some code, _, _ ->
            Option.fold ~none:code ~some:(fun detail -> code ^ ": " ^ detail) (message "detail")
        | None, Some reason, _ -> reason
        | None, None, Some projection -> "operation incomplete: " ^ projection
        | None, None, None -> fallback) result
  | `Assoc [] | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
      Error "missing response object"

let post_ack ~wait t ~path ~body =
  post_and_decode ~wait t ~path ~body ~decode:decode_post_ack
