module Access = Keeper_fork_access
module Policy = Keeper_fork_policy
module Store = Keeper_fork_store
module Runner = Keeper_fork_runner
module Radio = Keeper_fork_radio
module Source = Lane_webhook_ingress_store
module Lane = Keeper_lane_addon_runtime
module Export = Lane_addon_tool_export
module Surface = Keeper_capability_surface

let ( let* ) = Result.bind
let ( let+ ) result f = Result.map f result
let check condition message = if condition then Ok () else Error message

type delivery = { wire : Radio.wire; origin : Source.origin }

let delivery ~config ~keeper ~event =
  let* found = Eio_guard.run_in_systhread ~label:"keeper-fork-invitation" (fun () ->
    Source.owned_body ~config ~access:(Lane_addon_sources.Keeper keeper) ~event_id:event) in
  match found with
  | Some ({source=Sender (Named _);origin;_}, body)
    when origin.identity = Lane_webhook_config.Installation
         && origin.protocol = Lane_webhook_config.Masc_v1
         && String.equal origin.binding_id origin.output_id ->
    Ok (Option.map (fun wire -> {wire;origin})
          (Radio.wire ~keeper ~event ~installation:origin.installation_id
             ~output:origin.output_id ~body))
  | Some ({source=(Sender (Named _ | Unnamed) | Test_signal);_}, _) | None -> Ok None
;;

let restore ~config (row : Store.row) =
  let* event, installation, output = match row.input.source with
    | Thought _ -> Error "personal work has no radio authority"
    | Panel_delivery p -> Ok (p.event, p.installation, p.output)
    | Panel p -> Ok (p.event, p.installation, p.output) in
  let* original = delivery ~config ~keeper:row.input.keeper ~event in
  match original with
  | Some d when String.equal d.origin.installation_id installation
                && String.equal d.origin.output_id output -> Ok d
  | None | Some _ -> Error "radio invitation no longer belongs to the original route"
;;

let surface ~config ~exports (meta : Keeper_meta_contract.keeper_meta)
    (profile : Keeper_types_profile.keeper_profile_defaults) =
  let snapshot = Keeper_agent_run.capture_skill_snapshot ~base_path:config.Workspace.base_path in
  let frozen = Keeper_turn_tool_authority.capture_with_exports
      ~config ~keeper_name:meta.name ~snapshot ~exports in
  Surface.create_with_descriptors_policy
    ~masc_enabled:(Keeper_meta_contract.effective_masc_tools_enabled meta)
    ~tool_descriptors:frozen.descriptors ~tool_deny:profile.tool_deny
    ~sandbox_profile:meta.sandbox_profile ~skill_names:profile.skill_names
    ~global_skill_catalog:frozen.preparation.catalog ~skill_inventory:frozen.preparation.inventory
;;

let admitted surface {origin;_} name =
  let export =
    Option.bind (Surface.find_descriptor_by_name surface name)
      (fun d -> Keeper_tool_descriptor.lane_addon_export d.runtime_handler) in
  let* export = Option.to_result ~none:("unavailable to this Keeper: " ^ name) export in
  let* () = check
      (Export.belongs_to export.owner ~run_id:origin.run_id ~installation_id:origin.installation_id
         ~package_id:"radio" && String.equal export.tool.name name)
      "tool belongs to a different station" in
  let* marker = Lane_addon_call_context.webhook_input_schema export.tool.input_schema in
  let+ () = check (Option.is_some marker) "station lacks verified panel delivery" in
  export
;;

let panel_tools ~config (host : Access.t) d =
  let inventory = Lane.snapshot ~config ~keeper_name:host.meta.name in
  let belongs (export : Export.t) = Export.belongs_to export.owner ~package_id:"radio"
      ~run_id:d.origin.run_id ~installation_id:d.origin.installation_id in
  if not (List.exists belongs inventory.exports) then Ok None
  else
    let tools = surface ~config ~exports:inventory.exports host.meta host.profile in
    let* reader = admitted tools d "radio_inbox" in
    let* writer = admitted tools d "radio_panel_reply" in
    let+ () = check (Export.equal_owner reader.owner writer.owner)
        "the radio tools do not share one worker" in
    Some (tools, reader, writer)
;;

(* Use only the producer's typed disposition and structured result. An
   envelope, a diagnostic string or a delivered request is not an answer. *)
let call ~config ~keeper ~tools export arguments =
  let result = Lane.call_admitted ~config ~keeper_name:keeper ~surface:tools ~export ~arguments in
  match result.disposition with
  | Completed () ->
    (match result.data with
     | Some (`Assoc fields) ->
       (match List.filter (fun (key, _) -> String.equal key "structuredContent") fields with
        | [_, value] -> Ok value
        | [] | _ :: _ -> Error (Radio.Unknown "missing or ambiguous station result"))
     | None | Some _ -> Error (Radio.Unknown "missing station result"))
  | Deferred () -> Error (Radio.Unknown "the station has not confirmed this request")
  | Failed _ ->
    match result.failure_effect_disposition with
    | Proven_pre_effect -> Error (Radio.Before_effect "the station refused the invitation request")
    | Proven_post_effect | Effect_outcome_unknown -> Error (Radio.Unknown "station outcome unconfirmed")
;;

let inbox ~config ~keeper ~tools reader d =
  call ~config ~keeper ~tools reader (Radio.inbox d.wire)
  |> Result.map_error (function Radio.Unknown why | Before_effect why -> why)
;;

let invitation ~(config : Workspace.config) ~keeper ~event =
  let base_path = config.base_path in
  let* policy = Policy.load ~base_path in
  if Policy.slots policy ~keeper = 0 then Ok None
  else
    let* found = delivery ~config ~keeper ~event in
    match found with
    | Some d when Policy.allows_panel policy ~keeper ~installation:d.origin.installation_id
                    ~output:d.origin.output_id ->
      let* host = Access.capture ~base_path ~keeper in
      let* () = check
          (Keeper_turn_driver.can_run_fork ~keeper_name:keeper ~runtime_id:host.route)
          "no candidate for an isolated radio answer" in
      let+ tools = panel_tools ~config host d in
      Option.map (fun _ ->
        let source = Keeper_fork.Panel_delivery
            {installation=d.origin.installation_id; output=d.origin.output_id; event} in
        Access.input host ~parent:event ~subject:"radio_panel_ask" ~context:event ~source) tools
    | None | Some _ -> Ok None
;;

let live ~(config : Workspace.config) (row : Store.row) =
  let* d = restore ~config row in
  let* host = Access.recheck ~base_path:config.base_path row.input in
  let+ current = panel_tools ~config host d in
  Option.map (fun (tools,reader,writer) -> d,host,tools,reader,writer) current
;;

let capture ~config (row : Store.row) =
  match live ~config row with
  | Error why -> Runner.Refusal why
  | Ok None -> Runner.Not_available
  | Ok (Some (d,_,tools,reader,_)) ->
    match inbox ~config ~keeper:row.input.keeper ~tools reader d with
    | Error why -> Runner.Refusal why
    | Ok payload ->
      match Radio.snapshot d.wire payload with
      | Error why -> Runner.Refusal why
      | Ok snap -> Runner.Question (snap.invitation,snap.context)
;;

let prepare ~(config : Workspace.config) (row : Store.row) ~compute =
  let keeper = row.input.keeper in
  match live ~config row with
  | Error why -> Runner.Failed why
  | Ok None -> Runner.Wait_for_station
  | Ok (Some (d,_,tools,reader,_)) ->
    let read () = inbox ~config ~keeper ~tools reader d in
    let send intent arguments =
      (* The worker itself checks the question revision inside its commit
         transaction, including after asynchronous voice synthesis. *)
      match live ~config intent with
      | Error why -> Error (Radio.Before_effect why)
      | Ok None -> Error (Radio.Before_effect "station unavailable before dispatch")
      | Ok (Some (_, _, tools, _, writer)) -> call ~config ~keeper ~tools writer arguments
    in
    Radio.prepare d.wire row ~read ~compute ~send
;;

let observe ~(config : Workspace.config) (row : Store.row) =
  let keeper = row.input.keeper in
  let read () =
    let* d = restore ~config row in
    let* meta, profile = Access.current_profile ~base_path:config.base_path ~keeper in
    let exports = (Lane.snapshot ~config ~keeper_name:keeper).exports in
    let tools = surface ~config ~exports meta profile in
    let* reader = admitted tools d "radio_inbox" in
    let+ payload = inbox ~config ~keeper ~tools reader d in
    Radio.closure_evidence d.wire row payload
  in
  match read () with
  | Error _ -> None
  | Ok evidence -> evidence
;;

let panel ~config : Keeper_fork_service.panel =
  {invitation=invitation ~config; capture=capture ~config; prepare=prepare ~config; observe=observe ~config}
;;
