(** HTTP routes for the verification domain.

    Kept as a dedicated file to avoid bloating
    [server_routes_http_routes_runtime.ml] — the verification domain is
    independent of runtime.

    - [GET /api/v1/verification/evidence] — exact retained Task/submission
      evidence for an authenticated operator.
    - [POST /api/v1/verification/verdict] — authenticated operator verdict.

    - [POST /api/v1/dashboard/tasks/cancel] — operator cancellation.

    The authority routes require a token-bound [CanAdmin] credential. A
    Keeper task action cannot reach them. *)

open Server_auth

module Http = Http_server_eio

type operator_verdict_request =
  { task_id : string
  ; verification_id : string
  ; verdict : Masc_domain.completion_verdict
  ; notes : string
  }

let non_empty_string_field fields key =
  match List.assoc_opt key fields with
  | Some (`String value) when String.trim value <> "" -> Ok (String.trim value)
  | Some _ -> Error (Printf.sprintf "%s must be a non-empty string" key)
  | None -> Error (Printf.sprintf "%s is required" key)
;;

let optional_string_field fields key =
  match List.assoc_opt key fields with
  | None | Some `Null -> Ok ""
  | Some (`String value) -> Ok (String.trim value)
  | Some _ -> Error (Printf.sprintf "%s must be a string" key)
;;

(* [verification_id] is the submission whose evidence the operator read, as
   the evidence route handed it out. The verdict carries it so the commit
   refuses when the producer has since resubmitted or superseded it. *)
let operator_verdict_fields = [ "task_id"; "verification_id"; "verdict"; "reason"; "notes" ]

let parse_operator_verdict_json = function
  | `Assoc fields ->
    let names = List.map fst fields in
    if List.exists (fun key -> not (List.mem key operator_verdict_fields)) names
       || List.length names <> List.length (List.sort_uniq String.compare names)
    then Error "unknown or duplicate verdict fields"
    else
    let open Result.Syntax in
    let* task_id = non_empty_string_field fields "task_id" in
    let* verification_id = non_empty_string_field fields "verification_id" in
    let* verdict_name = non_empty_string_field fields "verdict" in
    let* notes = optional_string_field fields "notes" in
    let* verdict =
      match String.lowercase_ascii verdict_name with
      | "approve" -> Ok Masc_domain.Verdict_approved
      | "reject" ->
        let* reason = non_empty_string_field fields "reason" in
        (* An operator's rejection names no flaws (RFC
           a-production-template-brings-qualified-desks-and-typed-checks D5). *)
        Ok (Masc_domain.Verdict_rejected { reason; flaws = None })
      | _ -> Error "verdict must be \"approve\" or \"reject\""
    in
    Ok { task_id; verification_id; verdict; notes }
  | _ -> Error "request body must be a JSON object"
;;

let operator_evidence_projection ~item_index ~config ~operator_id ~task_id ~verification_id =
  let module E = Workspace_verification_operator_evidence in
  let base_path = config.Workspace.base_path in
  Result.bind
    (E.inspect ~base_path ~operator_id ~task_id ~verification_id)
    (fun (inspection : E.inspection) ->
      match item_index with
      | Some index -> E.file_to_yojson ~base_path ~index inspection.access
      | None ->
        Ok (`Assoc ["task_id",`String inspection.task_id;
          "verification_id",`String inspection.verification_id;
          "producer",(match inspection.producer with Some w -> `String w | None -> `Null);
          "authority_kind",`String inspection.authority_kind;
          "authority_actor",`String inspection.authority_actor;
          "evidence",E.access_to_yojson ~base_path inspection.access]))
;;

let operator_evidence_json ~config ~operator_id ~task_id ~verification_id =
  operator_evidence_projection ~item_index:None ~config ~operator_id ~task_id ~verification_id
;;

let transition_receipt ~task_id fields (outcome : Workspace.transition_outcome) =
  `Assoc
    ([ "ok", `Bool true
     ; "task_id", `String task_id
     ; "message", `String outcome.message
     ; "noop", `Bool outcome.noop
     ] @ fields)
;;

let commit_operator_verdict ?workspace ~config ~operator_id request =
  let authority = Masc_domain.Human_operator { operator_id } in
  (* The shared verdict commit writes the repair obligation atomically and
     wakes the same delivery consumer used by system judgments and boot. It
     compares [request.verification_id] with the Task's live one under the
     backlog lock and answers [VerificationSuperseded] when they differ. *)
  Workspace.commit_verdict_r config ~authority ~verdict:request.verdict
    ~task_id:request.task_id ~verification_id:request.verification_id
    ~notes:request.notes ()
  |> Result.map (fun outcome ->
    let verdict =
      match request.verdict with
      | Masc_domain.Verdict_approved -> "approve"
      | Masc_domain.Verdict_rejected _ -> "reject"
    in
    let fields = [ "verification_id", `String request.verification_id; "verdict", `String verdict ] in
    let fields = match workspace with
      | None -> fields
      | Some matched -> ("workspace", matched) :: fields
    in
    transition_receipt ~task_id:request.task_id fields outcome)
;;

let error_json message =
  `Assoc [ "ok", `Bool false; "error", `String message ]
;;

let commit_operator_verdict_json ~config ~operator_id json : Httpun.Status.t * Yojson.Safe.t =
  match Workspace.validate_expected_workspace ~config json with
  | Error error -> Server_refusal.expected_workspace_error error
  | Ok args ->
    (match parse_operator_verdict_json args with
     | Error message -> `Bad_request, error_json message
     | Ok request ->
       (* Only echo the canonical paths the receiving workspace matched.
          Clients that supplied no workspace keep the original response. *)
       let workspace = List.assoc_opt "expected_workspace" (Yojson.Safe.Util.to_assoc json) in
       match commit_operator_verdict ?workspace ~config ~operator_id request with
       | Ok receipt -> `OK, receipt
       | Error error ->
         Server_auth.http_status_of_auth_error error,
         error_json (Masc_domain.masc_error_to_string error))
;;

(* Task cancellation is an operator lifecycle action, alongside the verdict
   boundary. Neither path grants agent tools authority over another owner. *)
let commit_operator_cancel_json ~config ~operator_id json =
  let open Result.Syntax in
  let invalid message =
    Error (Masc_domain.System (Masc_domain.System_error.ValidationError message))
  in
  match json with
  | `Assoc fields ->
    let names = List.map fst fields in
    let allowed = [ "task_id"; "reason"; "expected_workspace" ] in
    if List.exists (fun name -> not (List.mem name allowed)) names
       || List.length names <> List.length (List.sort_uniq String.compare names)
    then invalid "unknown or duplicate cancellation fields"
    else if not (List.mem_assoc "expected_workspace" fields)
    then invalid "expected_workspace precondition is required"
    else
      let* _ =
        match Workspace.validate_expected_workspace ~config json with
        | Ok args -> Ok args
        | Error Workspace.Invalid_workspace_precondition ->
          invalid "invalid expected_workspace precondition"
        | Error Workspace.Workspace_precondition_failed ->
          Error (Masc_domain.Task (Masc_domain.Task_error.InvalidState
            "workspace precondition failed"))
      in
      let required key =
        match non_empty_string_field fields key with
        | Ok value -> Ok value
        | Error message -> invalid message
      in
      let* task_id = required "task_id" in
      let* reason =
        match optional_string_field fields "reason" with
        | Ok value -> Ok value
        | Error message -> invalid message
      in
      Workspace.cancel_task_as_operator_r config ~operator_id ~task_id ~reason ()
      |> Result.map (transition_receipt ~task_id [ "action", `String "cancel" ])
  | _ -> invalid "request body must be a JSON object"
;;

type link_task_goal_error =
  | Link_invalid_request of string
  | Link_workspace_conflict of string
  | Link_assignment_error of Task.Goal_assignment.set_task_goal_error

let task_route_prefix = "/api/v1/tasks/"
let task_link_goal_suffix = "/link-goal"

let parse_link_task_goal_path (path : string) : string option =
  if not (String.starts_with ~prefix:task_route_prefix path)
     || not (String.ends_with ~suffix:task_link_goal_suffix path)
  then None
  else (
    let prefix_len = String.length task_route_prefix in
    let suffix_len = String.length task_link_goal_suffix in
    let middle_len = String.length path - prefix_len - suffix_len in
    if middle_len <= 0
    then None
    else (
      let raw_segment = String.sub path prefix_len middle_len in
      if String.contains raw_segment '/'
      then None
      else (
        let decoded = Uri.pct_decode raw_segment |> String.trim in
        if String.equal decoded "" || String.contains decoded '/'
        then None
        else Some decoded)))
;;

let commit_link_task_goal_json ~config ~operator_id ~task_id json
  : (Yojson.Safe.t, link_task_goal_error) result
  =
  let task_id = String.trim task_id in
  if String.equal task_id ""
  then Error (Link_invalid_request "task_id is required")
  else (
    match json with
    | `Assoc fields ->
      let names = List.map fst fields in
      let allowed = [ "goal_id"; "expected_workspace" ] in
      if List.exists (fun name -> not (List.mem name allowed)) names
         || List.length names <> List.length (List.sort_uniq String.compare names)
      then Error (Link_invalid_request "unknown or duplicate link-goal fields")
      else (
        let open Result.Syntax in
        let* () =
          if not (List.mem_assoc "expected_workspace" fields)
          then Error (Link_invalid_request "expected_workspace precondition is required")
          else (
            match Workspace.validate_expected_workspace ~config json with
            | Ok _ -> Ok ()
            | Error Workspace.Invalid_workspace_precondition ->
              Error (Link_invalid_request "invalid expected_workspace precondition")
            | Error Workspace.Workspace_precondition_failed ->
              Error (Link_workspace_conflict "workspace precondition failed"))
        in
        let* goal_id =
          match non_empty_string_field fields "goal_id" with
          | Ok value -> Ok value
          | Error msg -> Error (Link_invalid_request msg)
        in
        match Task.Goal_assignment.set_task_goal config ~task_id ~goal_id with
        | Ok () ->
          let actor =
            let trimmed = String.trim operator_id in
            if String.equal trimmed "" then "operator" else trimmed
          in
          Audit_log.log_action
            config
            ~agent_id:actor
            ~action:(Audit_log.Custom "task_link_goal")
            ~details:
              (`Assoc
                [ "task_id", `String task_id
                ; "goal_id", `String goal_id
                ])
            ~outcome:Audit_log.Success
            ();
          Ok
            (`Assoc
              [ "ok", `Bool true
              ; "task_id", `String task_id
              ; "goal_id", `String goal_id
              ])
        | Error err -> Error (Link_assignment_error err))
    | _ -> Error (Link_invalid_request "request body must be a JSON object"))
;;

let commit_link_task_goal_body ~config ~operator_id ~task_id body =
  match Yojson.Safe.from_string body with
  | json -> commit_link_task_goal_json ~config ~operator_id ~task_id json
  | exception Yojson.Json_error detail ->
    Error (Link_invalid_request ("invalid JSON: " ^ detail))
;;

let link_task_goal_response result : Httpun.Status.t * Yojson.Safe.t =
  match result with
  | Ok json -> `OK, json
  | Error (Link_invalid_request detail) -> `Bad_request, error_json detail
  | Error (Link_workspace_conflict detail) -> `Conflict, error_json detail
  | Error (Link_assignment_error (Task.Goal_assignment.Goal_source_unavailable unavailable)) ->
    `Service_unavailable, Goal_unavailable_envelope.to_yojson unavailable
  | Error
      (Link_assignment_error
         (( Task.Goal_assignment.Unknown_task _
          | Task.Goal_assignment.Unknown_goal _ ) as err)) ->
    `Not_found, error_json (Task.Goal_assignment.set_task_goal_error_to_string err)
  | Error
      (Link_assignment_error
         (( Task.Goal_assignment.Ambiguous_task _
          | Task.Goal_assignment.Ambiguous_goal _
          | Task.Goal_assignment.Goal_closed _
          | Task.Goal_assignment.Task_finished _
          | Task.Goal_assignment.Already_assigned _ ) as err)) ->
    `Conflict, error_json (Task.Goal_assignment.set_task_goal_error_to_string err)
  | Error
      (Link_assignment_error
         (( Task.Goal_assignment.Goal_lock_failed _
          | Task.Goal_assignment.Backlog_read_failed _
          | Task.Goal_assignment.Link_write_failed _ ) as err)) ->
    `Service_unavailable, error_json (Task.Goal_assignment.set_task_goal_error_to_string err)
;;

let add_routes router =
  router
  |> Server_route.get (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/verification/evidence" (fun state operator_id req reqd ->
            let request = req in let config = Mcp_server.workspace_config state in
            match Server_utils.query_param req "task_id",Server_utils.query_param req "verification_id" with
            | (None,_) | (_,None) ->
              respond_json_value_with_cors
                ~status:`Bad_request
                request
                reqd
                (error_json "task_id and verification_id query parameters are required")
            | Some task_id,Some verification_id ->
              let item_index = match Server_utils.query_param req "item_index" with
                | None -> Ok None
                | Some raw -> (match int_of_string_opt raw with
                    | Some index when index >= 0 -> Ok (Some index)
                    | Some _ | None -> Error "item_index must be a non-negative integer") in
              (match Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
                 Result.bind item_index (fun item_index ->
                   operator_evidence_projection ~item_index ~config ~operator_id ~task_id ~verification_id)) with
               | Ok json ->
                 respond_json_value_with_cors
                   request
                   reqd
                   (`Assoc [ "ok", `Bool true; "result", json ])
               | Error message ->
                 respond_json_value_with_cors
                   ~status:`Bad_request
                   request
                   reqd
                   (error_json message)))
  |> Server_route.prefix_post (Server_route.Token_permission Masc_domain.CanAdmin) task_route_prefix (fun state operator_id request reqd ->
           let path = Http.Request.path request in
           match parse_link_task_goal_path path with
           | None ->
             respond_json_value_with_cors
               ~status:`Not_found
               request
               reqd
               (error_json "unknown task action endpoint")
           | Some task_id ->
             let config = Mcp_server.workspace_config state in
             Http.Request.read_body_async reqd (fun body ->
               let status, json =
                 commit_link_task_goal_body ~config ~operator_id ~task_id body
                 |> link_task_goal_response
               in
               respond_json_value_with_cors ~status request reqd json))
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/dashboard/tasks/cancel" (fun state operator_id request reqd ->
           Http.Request.read_body_async reqd (fun body ->
             let result =
               try commit_operator_cancel_json
                 ~config:(Mcp_server.workspace_config state) ~operator_id
                 (Yojson.Safe.from_string body)
               with Yojson.Json_error message ->
                 Error (Masc_domain.System (Masc_domain.System_error.ValidationError
                   ("invalid JSON: " ^ message)))
             in
             match result with
             | Error error ->
               respond_json_value_with_cors
                 ~status:(Server_auth.http_status_of_auth_error error)
                 request reqd (error_json (Masc_domain.masc_error_to_string error))
             | Ok receipt ->
               respond_json_value_with_cors request reqd receipt))
  |> Server_route.post (Server_route.Token_permission Masc_domain.CanAdmin) "/api/v1/verification/verdict" (fun state operator_id request reqd ->
            Http.Request.read_body_async reqd (fun body ->
              let status, response =
                match Yojson.Safe.from_string body with
                | json -> commit_operator_verdict_json
                    ~config:(Mcp_server.workspace_config state) ~operator_id json
                | exception Yojson.Json_error message ->
                  `Bad_request, error_json ("invalid JSON: " ^ message)
              in
              respond_json_value_with_cors ~status request reqd response))


module For_testing = struct
  let commit_operator_cancel_json = commit_operator_cancel_json
  let parse_operator_verdict_json = parse_operator_verdict_json
  let operator_evidence_json = operator_evidence_json
  let commit_operator_verdict_json = commit_operator_verdict_json
  let commit_operator_verdict ~config ~operator_id request =
    commit_operator_verdict ~config ~operator_id request
end
