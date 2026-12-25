(** Mcp_tool_runtime_workspace — session startup tool handler.

    Handles: masc_start.

    Extracted from mcp_tool_runtime.ml to keep the runtime router small. *)

module Planning_eio = Task.Planning_eio

open Mcp_tool_runtime_types

(* Lifecycle handlers return [Tool_result.result option]
   directly, matching the shared MCP runtime alias. *)

let runtime_ok ~tool_name ~start_time body : Tool_result.result =
  Tool_result.ok ~tool_name ~start_time body
;;

let runtime_err_runtime ~tool_name ~start_time msg : Tool_result.result =
  Tool_result.make_err
    ~tool_name
    ~class_:Tool_result.Runtime_failure
    ~start_time
    msg
;;

let runtime_err_workflow ~tool_name ~start_time msg : Tool_result.result =
  Tool_result.make_err
    ~tool_name
    ~class_:Tool_result.Workflow_rejection
    ~start_time
    msg
;;

let masc_add_task_name =
  Tool_name.Task_name.to_string Tool_name.Task_name.Add_task

(** Argument extraction helpers bound to ctx.arguments. *)
let arg_get_string ctx key default =
  Safe_ops.json_string ~default key ctx.arguments

(** masc_start — bind the session to the workspace this server serves, with an
    optional first task. A server has one workspace, chosen when it started. *)
let handle_start ~tool_name ~start_time (ctx : context) : Tool_result.result option =
  let config = ctx.config in
  let agent_name = ctx.agent_name in
  let task_title = arg_get_string ctx "task_title" "" in
  (* Identity uniqueness is durable truth. An external agent
     binding under a name that already names a Keeper would poison every
     ledger attribution for that Keeper, so the join is refused at this
     boundary. Keeper runtimes do not bind through masc_start. *)
  let uniqueness_refusal =
    (* An unreadable census refuses the join: nothing was checked, so
       uniqueness is unproven. The keeper_names wrapper folds a census
       Error to [], which admitted the join exactly then. *)
    match Keeper_meta_store.keeper_names_result config with
    | Error census_error ->
      Some
        (Printf.sprintf
           "keeper name census unavailable (%s); retry once keeper metadata is readable"
           census_error)
    | Ok keeper_names ->
      (* Compare under the fold ledger attribution uses:
         [Keeper_identity.Keeper_id.of_string] lowercases, so "Alpha"
         and keeper "alpha" share one attribution id. A byte compare
         admits exactly the collision this gate exists to refuse. A
         Keeper name is already lowercase ([Keeper_id.Keeper_name]), so
         only the joining name is folded. *)
      let joining = String.lowercase_ascii (String.trim agent_name) in
      if List.exists (String.equal joining) keeper_names
      then
        Some
          (Printf.sprintf
             "%S already names a Keeper; join under a different agent name"
             agent_name)
      else None
  in
  match uniqueness_refusal with
  | Some reason ->
    Some
      (runtime_err_workflow ~tool_name ~start_time
         ("masc_start refused: " ^ reason))
  | None ->
  (* Binding is idempotent. *)
  let session_binding_result =
    try
      let _msg = Workspace.bind_session config ~agent_name ~capabilities:[] () in
      Ok ()
    with Eio.Cancel.Cancelled _ as e -> raise e | exn ->
      let msg = Tool_error.to_string (Tool_error.of_exn exn) in
      if String.length msg > 0 then Error msg else Error "session binding failed"
  in
  match session_binding_result with
  | Error e ->
    (* Session binding exception caught from [Workspace.bind_session] — internal failure. *)
    Some
      (runtime_err_runtime ~tool_name ~start_time
         (Printf.sprintf "masc_start failed while binding agent session: %s" e))
  | Ok () ->
    if String.equal task_title "" then
      Some
        (runtime_ok ~tool_name ~start_time
           (Printf.sprintf
              "masc_start complete: session bound as %s in workspace %s. No task created — use %s to create one."
              agent_name
              config.base_path
              masc_add_task_name))
    else begin
      match
        Workspace_task_create.add_task_with_result
          config ~title:task_title ~priority:3 ~description:""
      with
      | Error error ->
        let detail = Workspace_task_create.add_task_error_to_string error in
        Some
          (Tool_result.make_err
             ~tool_name
             ~class_:Tool_result.Runtime_failure
             ~start_time
             ~data:
               (`Assoc
                 [ ("agent_name", `String agent_name)
                 ; ( "effect_disposition"
                   , `String
                       (Tool_result.failure_effect_disposition_to_string
                          Tool_result.Proven_post_effect) )
                 ; ("error", `String detail)
                 ])
             (Printf.sprintf
                "masc_start failed while creating a task after binding session %s: %s"
                agent_name
                detail))
      | Ok created ->
        let task_id = created.task_id in
        let add_result = created.summary in
        match
          Workspace_task.claim_task_r config ~agent_name ~task_id ()
        with
        | Error error ->
          let failure_class =
            match error with
            | Masc_domain.Task _ | Masc_domain.Agent _ ->
              Tool_result.Workflow_rejection
            | Masc_domain.Auth _ ->
              Tool_result.Policy_rejection
            | Masc_domain.System
                (Masc_domain.System_error.IoError _
                | Masc_domain.System_error.LockContention _
                | Masc_domain.System_error.StorageUnavailable _) ->
              Tool_result.Dependency_unavailable
            | Masc_domain.System
                (Masc_domain.System_error.NotInitialized
                | Masc_domain.System_error.ValidationError _
                | Masc_domain.System_error.StructuredValidation _) ->
              Tool_result.Runtime_failure
          in
          Some
            (Tool_result.make_err
               ~tool_name
               ~class_:failure_class
               ~start_time
               ~data:
                 (`Assoc
                   [ ("task_id", `String task_id)
                   ; ("primary_result", `String add_result)
                   ; ( "effect_disposition"
                     , `String
                         (Tool_result.failure_effect_disposition_to_string
                            Tool_result.Proven_post_effect) )
                   ; ("error", `String (Masc_domain.to_string error))
                   ])
               (Printf.sprintf
                  "masc_start created task %s but claim failed: %s"
                  task_id
                  (Masc_domain.to_string error)))
        | Ok _claim_msg ->
          match Planning_eio.set_current_task config ~agent_name ~task_id with
          | Error msg ->
            (* [Planning_eio.set_current_task] internal store failure. *)
            Some
              (Tool_result.make_err
                 ~tool_name
                 ~class_:Tool_result.Runtime_failure
                 ~start_time
                 ~data:
                   (`Assoc
                     [ ("task_id", `String task_id)
                     ; ("primary_result", `String add_result)
                     ; ( "effect_disposition"
                       , `String
                           (Tool_result.failure_effect_disposition_to_string
                              Tool_result.Proven_post_effect) )
                     ; ("error", `String msg)
                     ])
                 (Printf.sprintf
                    "masc_start created and claimed task %s, but setting it current failed: %s"
                    task_id
                    msg))
          | Ok () ->
              Some
                (runtime_ok ~tool_name ~start_time
                   (Printf.sprintf
                      "masc_start complete: session bound as %s in workspace %s, task %s created+claimed+set as current."
                      agent_name config.base_path task_id))
    end
