open Lane_addon_types
module Lifecycle = Lane_addon_lifecycle

type tool_export = Lane_addon_tool_export.t = private
  { owner : Lane_addon_tool_export.owner; instance_id : string; tool : Mcp_protocol.Mcp_types.tool }
type tool_call_error = Unavailable of string | Outcome_unknown of string
  | Host_refusal of Lane_addon_call_context.host_refusal
type skill_export_owner = Declaration of string | Instance of string
type skill_export = { owner : skill_export_owner; instance_id : string; package : package }
let skill_source_id = function
  | Declaration id -> "lane-" ^ Agent_core_sha256.(to_hex (digest_string ("declaration\x00" ^ id)))
  | Instance id -> "lane-" ^ Agent_core_sha256.(to_hex (digest_string ("instance\x00" ^ id)))
(* A declared installation publishes its Skills under its declaration id, a
   manual attachment under its own instance id. *)
let skill_export_owner ~installation_id ~instance_id = match installation_id with
  | Some id -> Declaration id
  | None -> Instance instance_id
let skill_export_handler = ref None
let register_skill_export_handler handler = skill_export_handler := Some handler
let installation_exports ((e : Lane_addon_instance.entry), connection) =
  connection.Lane_addon_instance.worker.Lane_addon_instance.exported_tools () |> List.filter_map (fun (tool : Mcp_protocol.Mcp_types.tool) ->
    if List.mem tool.Mcp_protocol.Mcp_types.name e.Lane_addon_instance.package.exported_tools
    then Some (Lane_addon_tool_export.create ~owner:connection.Lane_addon_instance.export_owner ~tool) else None)
(* Public tools are the exports of MCP tool installations. Keeper tool lists,
   MCP tools/list and lookups by name read only these, and one public name
   names one installation. A browser service's export is called only by the
   browser host, which finds the installation by its identity; several browser
   installations may export the same name. *)
let serves_public_tools (service : Lane_addon_types.worker_service) = match service with
  | Mcp_tools -> true
  | Browser_service _ -> false
let public_reading (reading : Lane_addon_instance.live_reading) = ({
  Lane_addon_instance.ready = List.filter (fun ((e : Lane_addon_instance.entry), _) -> serves_public_tools e.Lane_addon_instance.package.worker_service) reading.Lane_addon_instance.ready;
  unready = List.filter (fun (unready : Lane_addon_unready.t) -> serves_public_tools unready.service) reading.Lane_addon_instance.unready;
} : Lane_addon_instance.live_reading)
let reading_exports (reading : Lane_addon_instance.live_reading) =
  List.concat_map installation_exports (public_reading reading).Lane_addon_instance.ready
let browser_reading_exports (reading : Lane_addon_instance.live_reading) =
  reading.Lane_addon_instance.ready |> List.filter (fun ((e : Lane_addon_instance.entry), _) -> not (serves_public_tools e.Lane_addon_instance.package.worker_service))
  |> List.concat_map installation_exports
(* [export] is still served by the incarnation that published it: a public
   export where its name is not quarantined, a browser export by identity. *)
let export_current ~reserved (reading : Lane_addon_instance.live_reading) (export : tool_export) =
  let same (current : tool_export) =
    Lane_addon_tool_export.equal_owner current.owner export.owner && current.tool = export.tool in
  List.exists same (Lane_addon_tool_export.isolate ~reserved (reading_exports reading)).exports
  || List.exists same (browser_reading_exports reading)
(* A held export that is no longer live names its own incarnation's state when
   that incarnation is still visible; [ended] is the text when it is not. *)
let installation_ended = "Add-on tool installation is no longer available"
let ended_export ~ended (reading : Lane_addon_instance.live_reading) (export : tool_export) =
  match List.find_opt (fun (unready : Lane_addon_unready.t) ->
    String.equal unready.instance_id export.instance_id) reading.Lane_addon_instance.unready with
  | Some unready -> Unavailable (Lane_addon_unready.message unready)
  | None -> Unavailable ended

type export_snapshot = {
  exports : tool_export list;
  conflicts : Lane_addon_tool_export.conflict list;
  unready : Lane_addon_unready.t list;
}
let current_reading ~config ~access =
  let root = Lane_addon_instance.store_directory config in
  match Hashtbl.find_opt Lane_addon_instance.managers root with
  | None -> ({ Lane_addon_instance.ready = []; unready = [] } : Lane_addon_instance.live_reading)
  | Some m -> Lane_addon_instance.live_reading m access

let tool_export_snapshot ~config ~access ~reserved = Eio_context.run_on_owner_domain (fun () ->
  let reading = public_reading (current_reading ~config ~access) in
  let isolated = Lane_addon_tool_export.isolate ~reserved (reading_exports reading) in
  ({ exports = isolated.exports; conflicts = isolated.conflicts; unready = reading.Lane_addon_instance.unready } : export_snapshot))

let exported_tool_names ~config = Eio_context.run_on_owner_domain (fun () ->
  let root = Lane_addon_instance.store_directory config in
  match Hashtbl.find_opt Lane_addon_instance.managers root with
  | None -> []
  | Some m ->
      Lane_addon_instance.entries m
      |> List.concat_map (fun (e : Lane_addon_instance.entry) ->
             match (serves_public_tools e.Lane_addon_instance.package.worker_service, Lane_addon_instance.readiness e) with
             | true, Lane_addon_instance.Ready _ -> e.Lane_addon_instance.package.exported_tools
             | true, (Lane_addon_instance.Unready _ | Lane_addon_instance.Gone) | false, (Lane_addon_instance.Ready _ | Lane_addon_instance.Unready _ | Lane_addon_instance.Gone) -> [])
      |> List.sort_uniq String.compare)

let directed_exports reading ~reserved ~route =
  Lane_addon_tool_export.for_webhook route ~reserved (reading_exports reading)

let webhook_exports ~config ~access ~reserved ~route =
  Eio_context.run_on_owner_domain (fun () ->
    directed_exports (current_reading ~config ~access) ~reserved ~route)

let webhook_availability ~config ~access ~reserved ~route =
  Eio_context.run_on_owner_domain (fun () ->
    Lane_addon_tool_export.webhook_availability route ~reserved
      (reading_exports (current_reading ~config ~access)))

type tool_execution = {
  export : tool_export;
  installation_id : string option;
  package_id : string;
  configuration_revision : string option;
  exact_waiting : Lane_addon_instance.exact_wait list;
  last_cycle_at : float option;
  host_issue : Lane_addon_instance.host_issue option;
}
type tool_execution_snapshot = {
  serving : tool_execution list;
  conflicts : Lane_addon_tool_export.conflict list;
  unready : Lane_addon_unready.t list;
}
let tool_execution_snapshot ~config ~access ~reserved = Eio_context.run_on_owner_domain (fun () ->
  let reading = public_reading (current_reading ~config ~access) in
  let isolated = Lane_addon_tool_export.isolate ~reserved (reading_exports reading) in
  let serving = List.filter_map (fun (export : tool_export) ->
    match List.find_opt (fun ((entry : Lane_addon_instance.entry), connection) ->
      String.equal entry.Lane_addon_instance.instance_id export.instance_id
      && Lane_addon_tool_export.equal_owner connection.Lane_addon_instance.export_owner export.owner) reading.Lane_addon_instance.ready with
    | None -> None
    | Some (entry, _) -> Some {
        export;
        installation_id=Option.map (fun (owner : Lane_addon_retained_binding.configuration_owner) -> owner.Lane_addon_retained_binding.id) entry.Lane_addon_instance.configuration;
        package_id=entry.Lane_addon_instance.package.id;
        configuration_revision=Option.map (fun (owner : Lane_addon_retained_binding.configuration_owner) -> owner.Lane_addon_retained_binding.revision) entry.Lane_addon_instance.configuration;
        exact_waiting=entry.Lane_addon_instance.host_status.Lane_addon_instance.exact_waiting;
        last_cycle_at=entry.Lane_addon_instance.host_status.Lane_addon_instance.observed_at;
        host_issue=entry.Lane_addon_instance.host_status.Lane_addon_instance.issue;
      }) isolated.exports in
  ({serving;conflicts=isolated.conflicts;unready=reading.Lane_addon_instance.unready} : tool_execution_snapshot))

let tool_execution_skill_owner (serving : tool_execution) =
  skill_export_owner ~installation_id:serving.installation_id ~instance_id:serving.export.instance_id

type export_observation = {
  instance_id : string;
  observation_seq : int;
  max_bytes : int;
  refreshing : bool;
  output : output;
}
type export_refusal =
  | Unready_installations of Lane_addon_unready.t * Lane_addon_unready.t list
  | Not_yet_observed of { installation : string; package_id : string }
  | Ambiguous_installations of string list
let export_refusal_message = function
  | Unready_installations (first, rest) ->
      String.concat "; " (List.map Lane_addon_unready.message (first :: rest))
  | Not_yet_observed {installation; package_id} ->
      Printf.sprintf "Add-on installation %s (package %s) has no completed observation yet" installation package_id
  | Ambiguous_installations installations ->
      "multiple visible installations provide this export: " ^ String.concat ", " installations

(* The cached observation of the one installation among [entries]. A
   detaching incarnation gives way to its replacement; only when none remains
   does it explain why the observation cannot be read. *)
let observation_of_entries entries =
  let serving, detaching = entries
    |> List.filter_map (fun (e : Lane_addon_instance.entry) -> match Lane_addon_instance.readiness e with
      | Lane_addon_instance.Gone -> None
      | Lane_addon_instance.Unready Lane_addon_unready.Detaching -> Some (Either.Right e)
      | Lane_addon_instance.Ready _ | Lane_addon_instance.Unready (Lane_addon_unready.Starting | Stopping | Failed _) -> Some (Either.Left e))
    |> List.partition_map Fun.id in
  match serving, List.map (fun e -> Lane_addon_instance.unready_of e Lane_addon_unready.Detaching) detaching with
  | [], [] -> Ok None
  | [], first :: rest -> Error (Unready_installations (first, rest))
  | [e], ([] | _ :: _) ->
      (match Lane_addon_instance.readiness e with
       | Lane_addon_instance.Unready reason -> Error (Unready_installations (Lane_addon_instance.unready_of e reason, []))
       | Lane_addon_instance.Gone -> Ok None
       | Lane_addon_instance.Ready _ ->
           if e.Lane_addon_instance.seq = 0 then Error (Not_yet_observed {installation=Lane_addon_instance.installation_name e;package_id=e.Lane_addon_instance.package.id})
           else Ok (Some {instance_id=e.Lane_addon_instance.instance_id;observation_seq=e.Lane_addon_instance.seq;max_bytes=(Lane_addon_types.max_reply_bytes e.Lane_addon_instance.package);
             refreshing=e.Lane_addon_instance.state = Lifecycle.Observing || e.Lane_addon_instance.pending <> Lane_addon_instance.Idle || e.Lane_addon_instance.active_tool_calls > 0 || Option.is_some e.Lane_addon_instance.current_action;output=e.Lane_addon_instance.output}))
  | _ :: _ :: _, ([] | _ :: _) -> Error (Ambiguous_installations (List.map Lane_addon_instance.installation_name serving))
let observation_for_export ~config ~access ~name = Eio_context.run_on_owner_domain (fun () ->
  let root = Lane_addon_instance.store_directory config in
  match Hashtbl.find_opt Lane_addon_instance.managers root with
  | None -> Ok None
  | Some m -> observation_of_entries (Lane_addon_instance.entries m |> List.filter (fun (e : Lane_addon_instance.entry) ->
      Lane_addon_visibility.can_read access e.Lane_addon_instance.visibility && List.mem name e.Lane_addon_instance.package.exported_tools)))
