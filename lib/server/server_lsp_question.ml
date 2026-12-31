(* GET /api/v1/lsp/question: the operator asks a Keeper's language server
   about a name, as keeper_code_query's [question] does for the Keeper
   itself, or for a file's outline ([question=symbols], path only).
   The server runs in that Keeper's sandbox, for this one question (RFC
   keeper-lsp-runs-inside-the-sandbox D6, B3). Nothing runs on the host. *)

module Http = Http_server_eio

let respond ~status request reqd json = Http.Response.json_value ~status ~request json reqd

let refuse ~status request reqd message =
  respond ~status request reqd (Server_refusal.json ~fields:[ "ok", `Bool false ] message)
;;

(* Convert query numbers to JSON before using the same parser as a Keeper. *)
let number_arg uri name =
  match Uri.get_query_param uri name with
  | None -> Ok []
  | Some raw ->
    (match int_of_string_opt (String.trim raw) with
     | Some n -> Ok [ name, `Int n ]
     | None -> Error (Printf.sprintf "%s must be a whole number, got %S" name raw))
;;

let args_of uri =
  let text name =
    match Uri.get_query_param uri name with
    | Some raw -> [ name, `String raw ]
    | None -> []
  in
  match number_arg uri "line", number_arg uri "occurrence" with
  | Error message, _ | _, Error message -> Error message
  | Ok line, Ok occurrence ->
    let args =
      `Assoc
        (text "question" @ text "path" @ text "cwd" @ text "endpoint"
         @ line @ text "symbol" @ occurrence)
    in
    Result.map (fun () -> args) (Keeper_tool_code_query.validate_args args)
;;

(* As the browser surface reads a tool result: a missing dependency is the
   sandbox's, a runtime failure is the server's answer, the rest is the
   request's. *)
let status_of_failure : Tool_result.tool_failure_class -> Httpun.Status.t = function
  | Tool_result.Dependency_unavailable -> `Service_unavailable
  | Tool_result.Runtime_failure -> `Bad_gateway
  | Tool_result.Policy_rejection | Tool_result.Workflow_rejection | Tool_result.Operator_cancelled ->
    `Bad_request
;;

(* The shape the route answered with before the server moved into the
   sandbox: [ok] and [data], and on a failure the tool's message as [error]
   beside the tool's own fields. *)
let reply request reqd (execution : Keeper_tool_execution.t) =
  let data = Option.value execution.data ~default:`Null in
  match execution.disposition with
  | Tool_result.Completed () ->
    respond ~status:`OK request reqd (`Assoc [ "ok", `Bool true; "data", data ])
  | Tool_result.Failed class_ ->
    let error =
      match data with
      | `Assoc fields ->
        (match List.assoc_opt "message" fields with
         | Some (`String message) -> message
         | Some _ | None -> execution.raw_output)
      | _ -> execution.raw_output
    in
    respond ~status:(status_of_failure class_) request reqd
      (`Assoc [ "ok", `Bool false; "error", `String error; "data", data ])
  | Tool_result.Deferred () ->
    (* Only the Gate parks a question, and an operator's does not pass it. *)
    refuse ~status:`Internal_server_error request reqd
      "the question was deferred, and an operator's question has nothing to wait for"
;;

(* The operator holds CanAdmin for this route and is not judged again: the
   Gate judges what a Keeper asks for (D5, D7). *)
let run_now ~input:_ ~call_summary:_ ask = ask ()

let answer ~endpoint ~clock ~servers ~config ~meta ~args =
  Keeper_tool_code_query.handle_with_endpoint
    ~endpoint
    ~clock
    ~servers
    ~config
    ~meta
    ~authorize:run_now
    ~args
;;

let host_tree_refusal =
  "a language server answers only about a Keeper's tree, inside its sandbox; \
   name the Keeper with keeper=. A repository or the project is on the host, \
   and no language server runs there."
;;

let handle (state : Server_route.state) (_identity : string) request reqd =
  let uri = Uri.of_string request.Httpun.Request.target in
  let config = Mcp_server.workspace_config state in
  match Uri.get_query_param uri "keeper", Uri.get_query_param uri "repo_id" with
  | _, Some _ | None, None -> refuse ~status:`Bad_request request reqd host_tree_refusal
  | Some name, None ->
    (* The query is read first, so a malformed one answers 400 whatever the
       Keeper's record or its guest say. *)
    (match args_of uri with
     | Error message -> refuse ~status:`Bad_request request reqd message
     | Ok args ->
       (match Keeper_meta_store.read_effective_meta config name with
        | Error error ->
          refuse ~status:`Internal_server_error request reqd
            (Printf.sprintf "the Keeper %s could not be read: %s" name error)
        | Ok None -> refuse ~status:`Not_found request reqd ("no Keeper is named " ^ name)
        | Ok (Some meta) ->
          (match Eio_context.get_clock_opt () with
           | None ->
             refuse ~status:`Service_unavailable request reqd
               "a language server needs the Eio clock, and none is set here"
           | Some clock ->
             (* Reached without starting a stopped guest: the guest's life is
                its Keeper's turn's, and a read from outside does not spend a
                boot (D6). A running one that another build of masc started
                answers nothing, so it is replaced first. Docker has no
                endpoint and is refused here. *)
             (match
                Result.bind
                  (Keeper_sandbox_remote_lane.replace_guest_of_another_build
                     ~timeout_sec:
                       (Env_config_sandbox.Shell_timeout.timeout_sec
                          ~bucket:Env_config_sandbox.Shell_timeout.Read ())
                     ~config ~meta)
                  (fun () -> Keeper_sandbox_remote_lane.attached_guest_endpoint ~config ~meta ())
              with
              | Error detail ->
                refuse ~status:`Service_unavailable request reqd
                  ("the Keeper's sandbox is not reachable: " ^ detail)
              | Ok endpoint ->
                reply request reqd
                  (answer ~endpoint ~clock ~servers:(Runtime.lsp_servers ()) ~config ~meta
                     ~args)))))
;;
