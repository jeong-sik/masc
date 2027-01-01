module Access = Keeper_fork_access
module Store = Keeper_fork_store
module Runner = Keeper_fork_runner
module Radio = Keeper_fork_radio
module Source = Lane_webhook_ingress_store
module Binding = Lane_webhook_binding
module Lane = Keeper_lane_addon_runtime
module Export = Lane_addon_tool_export
module Surface = Keeper_capability_surface

open Result.Syntax
let check condition message = if condition then Ok () else Error message

type delivery = { notice : Radio.notice; origin : Source.origin; event : string }

let private_line ~config {origin;notice;_} =
  let+ role = Binding.retained_fork ~config ~installation_id:origin.installation_id
      ~binding_id:origin.binding_id ~authority_revision:origin.authority_revision
      ~output_id:origin.output_id |> Result.map_error Binding.error_to_string in
  match role with
  | None -> None
  | Some (Radio_panel {guest}) -> Radio.wire ~guest notice
;;

let require_line ~config d =
  let* line = private_line ~config d in
  Option.to_result ~none:"the station no longer invites this guest" line
;;

let delivery ~config ~keeper ~event =
  let* found = Eio_guard.run_in_systhread ~label:"keeper-fork-invitation" (fun () ->
    Source.owned_body ~config ~access:(Lane_addon_sources.Keeper keeper) ~event_id:event)
    |> Result.map_error Source.body_unread_to_string in
  match found with
  | Some ({source=Sender (Named _);origin;_}, body)
    when Lane_webhook_config.supports_fork ~identity:origin.identity ~protocol:origin.protocol ->
    let notice = Radio.notice ~keeper ~installation:origin.installation_id
        ~output:origin.output_id ~event ~body in
    Ok (Option.map (fun notice -> {notice;origin;event}) notice)
  | Some ({source=(Sender (Named _ | Unnamed) | Test_signal);_}, _) | None -> Ok None
;;

let restore ~config (row : Store.row) =
  let* event, installation, output = match row.input.source with
    | Thought _ | Dialogue _ -> Error "work has no radio authority"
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
      ~config ~keeper_name:meta.name ~exports in
  let global_skill_catalog, _ = Keeper_skill_catalog.of_snapshot snapshot in
  Surface.create_with_descriptors_policy
    ~masc_tools:(Keeper_meta_contract.masc_tools meta)
    ~pull_requests_reader:Repository_pulls.(resolved_reader (current ()))
    ~tool_descriptors:frozen.descriptors
    ~tool_allow:profile.tool_allow ~tool_deny:profile.tool_deny
    ~withheld_skill_sources:frozen.withheld_skill_sources
    ~skill_names:profile.skill_names
    ~global_skill_catalog ~skill_inventory:(Keeper_skill_inventory.of_snapshot snapshot)
;;

let admitted surface {origin;_} name =
  let export =
    Option.bind (Surface.find_descriptor_by_name surface name)
      (fun d -> Keeper_tool_descriptor.lane_addon_export d.runtime_handler) in
  let* export = Option.to_result ~none:("unavailable to this Keeper: " ^ name) export in
  let* () = check
      (Export.belongs_to export.owner ~run_id:origin.run_id ~installation_id:origin.installation_id
         ~package_id:origin.installation_id && String.equal export.tool.name name)
      "tool belongs to a different station" in
  let* marker = Lane_addon_call_context.webhook_input_schema export.tool.input_schema in
  let+ () = check (Option.is_some marker) "station lacks verified panel delivery" in
  export
;;

let route d : Export.webhook_route =
  {webhook_run=d.origin.run_id;webhook_installation=d.origin.installation_id;webhook_package=d.origin.installation_id}
;;

let exports ~config ~keeper d =
  Lane_addon_exports.webhook_exports ~config ~access:(Lane_addon_sources.Keeper keeper)
    ~reserved:(Unified_tool_registry.reserved_tool_names ()) ~route:(route d)
;;

let panel_tools ?(reject_replaced = false) ~config (host : Access.t) d =
  let keeper = host.meta.name in
  let availability =
    if reject_replaced then
      Lane_addon_exports.webhook_availability ~config
        ~access:(Lane_addon_sources.Keeper keeper)
        ~reserved:(Unified_tool_registry.reserved_tool_names ()) ~route:(route d)
    else
      match exports ~config ~keeper d with
      | { exports = []; conflicts = [] } -> Export.Unavailable
      | inventory -> Export.Serving inventory
  in
  match availability with
  | Export.Unavailable -> Ok None
  | Export.Replaced -> Error "the original radio run ended"
  | Export.Serving inventory ->
    let tools = surface ~config ~exports:inventory.exports host.meta host.profile in
    let* reader = admitted tools d "radio_inbox" in
    let* writer = admitted tools d "radio_panel_reply" in
    let+ () = check (Export.equal_owner reader.owner writer.owner)
        "the radio tools do not share one worker" in
    Some (tools, reader, writer)
;;

(* Use only the producer's typed disposition and structured result. An
   envelope, a diagnostic string or a delivered request is not an answer. *)
type station_error = Unready | Refused of string | Unknown of string

let call ~config ~keeper ~tools ~recheck ~route ~read export arguments =
  let* result =
    Lane.call_checked_webhook ~route ~recheck ~config ~keeper_name:keeper ~surface:tools
      ~export ~arguments
    |> Result.map_error (function
      | Lane_addon_exports.Host_refusal (Unavailable _ | Activity_unobserved _)
      | Unavailable _ -> Unready
      | Host_refusal (Rejected _ | Activity_disabled _) ->
          Refused "the host refused the invitation request"
      | Outcome_unknown _ ->
          if read then Unready else Unknown "station outcome unconfirmed") in
  match result.disposition with
  | Completed () ->
    (match result.data with
     | Some (`Assoc fields) ->
       (match List.filter (fun (key, _) -> String.equal key "structuredContent") fields with
        | [_, value] -> Ok value
        | [] | _ :: _ -> Error (Unknown "missing or ambiguous station result"))
     | None | Some _ -> Error (Unknown "missing station result"))
  | Deferred () -> Error (Unknown "the station has not confirmed this request")
  | Failed _ when read && Radio.inbox_unavailable result.data -> Error Unready
  | Failed _ ->
    match result.failure_effect_disposition with
    | Proven_pre_effect -> Error (Refused "the station refused the invitation request")
    | Proven_post_effect | Effect_outcome_unknown -> Error (Unknown "station outcome unconfirmed")
;;

let same_host ~base_path (original : Access.t) (row : Store.row) =
  let* live = Access.recheck ~base_path row.input in
  let* () = check (Keeper_lane.Id.equal live.lane original.lane
                    && live.meta.sandbox_profile = original.meta.sandbox_profile
                    && live.profile.tool_allow = original.profile.tool_allow
                    && live.profile.tool_deny = original.profile.tool_deny
                    && live.profile.skill_names = original.profile.skill_names)
      "Keeper lane or tool authority changed" in
  check (original.same_owner ()) "Keeper lifecycle changed during the invitation"
;;

(* A previous recording can delay the RPC after the initial check.
   Recheck local authority inside the worker turn, without another RPC
   or taking the configuration lock. *)
let same_line ~config d original row =
  let* _ = require_line ~config d in
  same_host ~base_path:config.base_path original row
;;

let before_rpc ~(config : Workspace.config) d original row () =
  let base_path = config.base_path in
  let verify () =
    let* runner = Keeper_fork_workspace.find ~base_path
        |> Option.to_result ~none:"fork supervisor is no longer serving" in
    let* allowed = Eio_guard.run_in_systhread ~label:"keeper-fork-intent" (fun () ->
      Store.can_issue (Runner.store runner) row Authorized)
      |> Result.map_error Store.describe in
    let* () = check allowed "fork reservation is no longer active" in
    same_line ~config d original row
  in
  verify () |> Result.map_error (fun why -> Lane_addon_call_context.Rejected why)
;;

let inbox ~(config : Workspace.config) ~keeper ~owner ~tools (reader : Export.t) d =
  let verify () =
    let base_path = config.base_path in
    match owner with
    | Some (host,row) -> same_line ~config d host row
    | None ->
      (* A prior lifetime can leave an unresolved destination. Only a
         current reader may observe closure. No draft is recovered here. *)
      let* _, profile = Access.current_profile ~base_path ~keeper in
      let matches_reader = Keeper_tool_deny.matches ~lane_addon:true ~name:reader.tool.name in
      let allowed =
        match profile.tool_allow with
        | None -> true
        | Some allow -> List.exists matches_reader allow
      in
      check (allowed && not (List.exists matches_reader profile.tool_deny))
        "station inbox access revoked"
  in
  let recheck () = verify () |> Result.map_error (fun why -> Lane_addon_call_context.Rejected why) in
  let* payload = call ~config ~keeper ~tools ~recheck ~route:(route d) ~read:true
      reader (Radio.inbox d.notice) in
  (* The read can outlive its authority. Check again before sealing the
     private question or handing it to a model. *)
  let* original = delivery ~config ~keeper ~event:d.event
      |> Result.map_error (fun _ -> Unready) in
  let* () = check (Option.exists (fun current -> current.origin = d.origin) original)
      "delivery changed during the read" |> Result.map_error (fun why -> Refused why) in
  let* () = if List.exists (fun candidate -> candidate == reader)
      (exports ~config ~keeper d).exports then Ok () else Error Unready in
  let+ () = verify () |> Result.map_error (fun why -> Refused why) in
  payload
;;

(* An idle Keeper, or one that cannot fork, answers the invitation in its
   own queue. Without an Owner there is no turn to branch from. *)
let busy ~base_path ~keeper =
  match Keeper_owner_registry.get ~base_path ~keeper_name:keeper with
  | Ok owner -> Keeper_owner.busy owner
  | Error _ -> false
;;

let invitation ~(config : Workspace.config) ~keeper ~event =
  let base_path = config.base_path in
  if not (Access.can_fork ~keeper && busy ~base_path ~keeper) then Ok None
  else
    let* owned = delivery ~config ~keeper ~event in
    let* addressed = match owned with
      | None -> Ok None
      | Some d ->
        let+ line = private_line ~config d in
        Option.map (fun _ -> d) line in
    match addressed with
    | Some d ->
      (* A Keeper that cannot branch now (tools off, no fork route, a
         changing lifecycle) answers in its own queue, as a channel reply
         does in Keeper_fork_access.offer_dialogue. *)
      (match Access.capture ~base_path ~keeper with
       | Ok host when Access.scoped host ->
         (* A named installation can still be starting when Patchbay
            replays its event. Retain only the opaque address. A present
            but disallowed tool surface still refuses the admission. *)
         let+ _ = panel_tools ~config host d in
         let source = Keeper_fork.Panel_delivery
             {installation=d.origin.installation_id; output=d.origin.output_id; event} in
         Some (Access.input host ~parent:event ~subject:"radio_panel_ask" ~context:event ~source)
       | Error _ | Ok _ -> Ok None)
    | None -> Ok None
;;

type active = {
  delivery : delivery;
  line : Radio.wire;
  host : Access.t;
  tools : Surface.t;
  reader : Export.t;
  writer : Export.t;
}

let live ?reject_replaced ~(config : Workspace.config) (row : Store.row) =
  let* d = restore ~config row in
  let* line = require_line ~config d in
  let* host = Access.recheck ~base_path:config.base_path row.input in
  let+ current = panel_tools ?reject_replaced ~config host d in
  Option.map (fun (tools,reader,writer) -> {delivery=d;line;host;tools;reader;writer}) current
;;

let capture ~config (row : Store.row) =
  match live ~reject_replaced:true ~config row with
  | Error why -> Runner.Refusal why
  | Ok None -> Runner.Not_available
  | Ok (Some {delivery=d;line;host;tools;reader;_}) ->
    match inbox ~config ~keeper:row.input.keeper ~owner:(Some (host,row)) ~tools reader d with
    | Error Unready -> Runner.Not_available
    | Error (Refused why | Unknown why) -> Runner.Refusal why
    | Ok payload ->
      match Radio.snapshot line payload with
      | Error why -> Runner.Refusal why
      | Ok snap -> Runner.Question (snap.invitation,snap.context)
;;

let prepare ~(config : Workspace.config) (row : Store.row) ~compute =
  let keeper = row.input.keeper in
  match live ~reject_replaced:true ~config row with
  | Error why -> Runner.Prepared (fun _ -> Runner.Failed (Rejected why))
  | Ok None -> Runner.Wait_for_station
  | Ok (Some {delivery=d;line;host=original;tools;reader;writer}) ->
    let send intent arguments =
      (* The worker itself checks the question revision inside its commit
         transaction, including after asynchronous voice synthesis. *)
      match live ~config intent with
      | Error why -> Error (Radio.Before_effect why)
      | Ok None -> Error (Radio.Before_effect "station unavailable before dispatch")
      | Ok (Some {delivery=current;writer=candidate;_}) ->
        (* A replacement can serve new questions. It cannot receive an
           answer generated against another owner's private snapshot. *)
        let* () = check (candidate == writer && current.origin = d.origin)
            "radio worker changed during preparation"
            |> Result.map_error (fun why -> Radio.Before_effect why) in
        let* () = same_host ~base_path:config.base_path original intent
            |> Result.map_error (fun why -> Radio.Before_effect why) in
        let recheck = before_rpc ~config d original intent in
        call ~config ~keeper ~tools ~recheck ~route:(route d) ~read:false writer arguments
        |> Result.map_error (function
          | Unready -> Radio.Before_effect "station unavailable before dispatch"
          | Refused why -> Radio.Before_effect why
          | Unknown why -> Radio.Unknown why)
    in
    match inbox ~config ~keeper ~owner:(Some (original,row)) ~tools reader d with
    | Error Unready -> Runner.Wait_for_station
    | Error (Refused why | Unknown why) -> Runner.Prepared (fun _ -> Runner.Failed (Rejected why))
    | Ok payload ->
      Runner.Prepared (fun running ->
        (* The worker can withdraw an invitation without changing its
           exports. This callback runs outside the worker mutex, including
           after provider waits. Never call inbox from an RPC recheck. *)
        let authorize () =
          let* fresh = inbox ~config ~keeper ~owner:(Some (original,running)) ~tools reader d
            |> Result.map_error (function
              | Unready -> Runner.Station_unavailable
              | Refused why | Unknown why -> Runner.Rejected why) in
          let* () = Radio.revalidate line running fresh
            |> Result.map_error (fun why -> Runner.Rejected why) in
          (* inbox has already rechecked delivery, reader and host. *)
          if List.exists ((==) writer) (exports ~config ~keeper d).exports
          then Ok ()
          else Error (Runner.Rejected "station writer changed before model dispatch") in
        Radio.prepare line running ~read:(fun () -> Ok payload)
          ~compute:(fun () -> compute ~running ~authorize) ~send)
;;

let observe ~(config : Workspace.config) (row : Store.row) =
  let keeper = row.input.keeper in
  let read () =
    (* An earlier send can outlive its signing key. The current reader
       must still own this exact receipt. Reading closure neither grants
       a private line nor reissues the effect. *)
    let* () = check (Store.held row) "no unresolved station call" in
    let* d = restore ~config row in
    let* meta, profile = Access.current_profile ~base_path:config.base_path ~keeper in
    let exports = (exports ~config ~keeper d).exports in
    let tools = surface ~config ~exports meta profile in
    let* reader = admitted tools d "radio_inbox" in
    let+ payload = inbox ~config ~keeper ~owner:None ~tools reader d
        |> Result.map_error (fun _ -> "no current evidence of closure") in
    Radio.closure_evidence d.notice row payload
  in
  match read () with
  | Error _ -> None
  | Ok evidence -> evidence
;;

let panel ~sw ~(config : Workspace.config) : Keeper_fork_service.panel =
  (* install-radio uses the installation name for the package, including
     nondefault stations. Subscribe on actual use, so station changes
     and recovery of older rows require no separate configuration cache.
     Only the supervisor's domain calls [watch]. *)
  let watched = Hashtbl.create 4 in
  let watch (row : Store.row) =
    let package = match row.input.source with
      | Panel p -> Some p.installation
      | Panel_delivery p -> Some p.installation
      | Thought _ | Dialogue _ -> None in
    match package with
    | Some package_id when not (Hashtbl.mem watched package_id) ->
      (match Keeper_fork_workspace.find ~base_path:config.base_path with
       | None -> ()
       | Some runner ->
         let live = Atomic.make true in
         let unsubscribe = Lane_addon_instance.subscribe_owner_events ~config ~package_id
             (function
               | Export_inventory_changed | Configuration_observed ->
                 if Atomic.get live then Runner.station_changed runner ~installation:package_id
               | Exact_result_delivered _ -> ()) in
         Eio.Switch.on_release sw (fun () -> Atomic.set live false; unsubscribe ());
         Hashtbl.add watched package_id ())
    | None | Some _ -> ()
  in
  { invitation=invitation ~config
  ; capture=(fun row -> watch row; capture ~config row)
  ; prepare=(fun row ~compute -> watch row; prepare ~config row ~compute)
  ; observe=(fun row -> watch row; observe ~config row)
  }
;;
