open Keeper_tool_shared_runtime

(** Runtime adapter for registered backend tools available to keeper turns.
    Path-bearing tools validate typed path fields in their owning decoder; this
    generic dispatcher never infers resources or access mode from JSON keys.

    Resolve one tag with the token. The registered handler or the tag
    implementation consumes the validated arguments inside the same span. *)

let unregistered_failure ?reason ~name () =
  let fields =
    [ "error", `String "unregistered_masc_tool"; "tool", `String name ]
  in
  let fields =
    match reason with
    | None -> fields
    | Some reason -> fields @ [ "reason", `String reason ]
  in
  Keeper_tool_execution.failure
    ~class_:Tool_result.Policy_rejection
    (Yojson.Safe.to_string (`Assoc fields))
;;

let current_meta (config : Workspace.config) keeper_name =
  match Keeper_registry.get ~base_path:config.base_path keeper_name with
  | Some entry when String.equal entry.meta.name keeper_name -> Some entry.meta
  | Some _ | None -> None
;;

let missing_keeper keeper_name =
  error_json (Printf.sprintf "keeper not found in registry: %s" keeper_name)
;;

(* A missing Keeper and a tag that declined the tool are final outcomes.
   Neither permits another dispatch. *)
let dispatch_tag ~config ~keeper_name ~invocation ~tag ~name ~args =
  let start_time = Tool_timing.start () in
  let error failure_class message =
    Tool_result.error ~failure_class ~tool_name:name ~start_time message in
  match current_meta config keeper_name with
  | None -> error Runtime_failure (missing_keeper keeper_name)
  | Some meta ->
    let agent_name = keeper_agent_sender ~meta in
    match !tag_dispatch_fn ~config ~keeper_name:meta.name ~agent_name ~invocation ~tag ~name ~args with
    | Some result -> result
    | None ->
      error Runtime_failure (Yojson.Safe.to_string
        (`Assoc
           [ "error", `String "tool_not_supported_in_keeper"
           ; "tool", `String name
           ; "hint", `String
               "tag dispatch returned None; tool may be unsupported, blocked, or misconfigured"
           ]))
;;

let session_refusal ~selected ~name =
  if Keeper_tool_descriptor_resolution.requires_mcp_session ~selected name then
    Some (Tool_result.error ~failure_class:Policy_rejection ~tool_name:name
      ~start_time:(Tool_timing.start ())
      (error_json (Printf.sprintf "tool '%s' requires MCP session (use keeper_* equivalent)" name)))
  else None
;;

let handle_registered_tool_with_outcome ~config ~keeper_name ~invocation ~name ~args =
  let selected = Tool_dispatch.Snapshot.current () in
  match Tool_dispatch.Snapshot.resolve selected ~name with
  | Error reason ->
    if Tool_dispatch.Snapshot.has_handler selected name then
      Some (match current_meta config keeper_name with
        | None -> Keeper_tool_execution.failure ~class_:Tool_result.Runtime_failure
                    (missing_keeper keeper_name)
        | Some _ -> unregistered_failure ~reason ~name ())
    else None
  | Ok route ->
    let tag = Tool_dispatch.route_tag route in
    let tag_handler = dispatch_tag ~config ~keeper_name ~invocation ~tag in
    let result = Tool_dispatch.guarded_keeper_dispatch ~route ~args
        ~before_handler:(session_refusal ~selected) ~tag_handler in
    Some (Keeper_tool_execution.of_tool_result result)
;;
