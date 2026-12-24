open Lane_addon_types
module Lifecycle = Lane_addon_lifecycle
module String_set = Set.Make (String)

let status_coverage e = {
  source_id = e.Lane_addon_instance.instance_id; incarnation = e.Lane_addon_instance.instance_id;
  cursor = Some (string_of_int e.Lane_addon_instance.seq);
  complete = (match Lane_addon_instance.phase_of e with
    | Attached | Detached -> e.Lane_addon_instance.seq > 0
    | Observing | Failed _ | Detaching -> false);
  detail = (match Lane_addon_instance.phase_of e with
    | Attached when e.Lane_addon_instance.seq > 0 -> None
    | Attached -> Some "no completed observation"
    | Observing -> Some "observation pending; showing last completed rows"
    | Failed message -> Some message
    | Detaching -> Some "cleanup pending; environment owners continue"
    | Detached -> Some "detached; history retained") }
(* Why a worker failed can be its own text, and both the phase and the status
   tell it. *)
let tells_a_failure e = match Lane_addon_instance.phase_of e with
  | Failed _ -> true
  | Attached | Observing | Detaching | Detached -> false
let depends_on ~(consumer : Lane_addon_instance.entry) ~(producer : Lane_addon_instance.entry) =
  let lane_changed = match producer.Lane_addon_instance.configuration with
    | Some owner -> consumer.Lane_addon_instance.run_id = producer.Lane_addon_instance.run_id && List.mem owner.Lane_addon_retained_binding.id consumer.Lane_addon_instance.input_installations
    | None -> false in
  let machine_changed = producer.Lane_addon_instance.visibility = Lane_addon_visibility.Shared && List.exists (fun machine ->
    List.mem (Machine_lane.screen_tool_name machine) producer.Lane_addon_instance.package.exported_tools
    && Lane_addon_sources.interested consumer.Lane_addon_instance.refresh_interest (Lane_addon_sources.Machine_changed machine))
    Machine_lane.all in
  (* A [browser_document] source reads the browser installation it names, so
     that installation's first and later observations, failure and detach
     change what the consumer can read. *)
  let browser_changed = match producer.Lane_addon_instance.package.worker_service, producer.Lane_addon_instance.configuration with
    | Browser_service _, Some owner ->
        Lane_addon_sources.reads_browser_installation consumer.Lane_addon_instance.refresh_interest owner.Lane_addon_retained_binding.id
    | Browser_service _, None | Mcp_tools, (Some _ | None) -> false in
  lane_changed || machine_changed || browser_changed

let machine_ready (e : Lane_addon_instance.entry) =
  e.Lane_addon_instance.state = Lifecycle.Attached && e.Lane_addon_instance.started && not e.Lane_addon_instance.stopping && e.Lane_addon_instance.seq > 0
  && e.Lane_addon_instance.pending = Lane_addon_instance.Idle && e.Lane_addon_instance.active_tool_calls = 0 && Option.is_none e.Lane_addon_instance.current_action
let resolve_machine_output m ~consumer_id machine =
  let name = Machine_lane.screen_tool_name machine in
  let candidates = Lane_addon_instance.entries m |> List.filter (fun (e : Lane_addon_instance.entry) ->
    e.Lane_addon_instance.visibility = Lane_addon_visibility.Shared
    && List.mem name e.Lane_addon_instance.package.exported_tools
    && match Lane_addon_instance.phase_of e with Detached | Detaching -> false | Attached | Observing | Failed _ -> true) in
  match candidates with
  | [e] when e.Lane_addon_instance.instance_id = consumer_id -> Error "a machine cannot capture its own output"
  | [e] when machine_ready e ->
      Ok {Lane_addon_sources.worker_instance=e.Lane_addon_instance.instance_id;worker_seq=e.Lane_addon_instance.seq;
        worker_max_bytes=(Lane_addon_types.max_reply_bytes e.Lane_addon_instance.package);worker_output=e.Lane_addon_instance.output}
  | [e] ->
      if e.Lane_addon_instance.active_tool_calls > 0 || Option.is_some e.Lane_addon_instance.current_action then
        e.Lane_addon_instance.deferred_captures <- String_set.add consumer_id e.Lane_addon_instance.deferred_captures;
      Error (match Lane_addon_instance.readiness e with
      | Lane_addon_instance.Unready reason -> Lane_addon_instance.unready_message e reason
      | Lane_addon_instance.Ready _ | Lane_addon_instance.Gone -> if e.Lane_addon_instance.seq = 0 then "machine worker has no completed observation yet"
          else "machine worker observation is refreshing")
  | [] -> Error "no shared machine worker is attached"
  | _ -> Error "multiple shared workers provide the machine"

let resolve_lane_output m ~access ~visibility ~shared_storage ~run_id ~installation_id =
  let producers = Lane_addon_instance.entries m |> List.filter_map (fun e -> match e.Lane_addon_instance.configuration with
    | Some owner when owner.Lane_addon_retained_binding.id = installation_id -> Some (e, owner) | Some _ | None -> None) in
  match producers with
  | [e, _] when not (Lane_addon_visibility.can_read access e.Lane_addon_instance.visibility) -> Error "upstream installation is unavailable to this caller"
  | [e, _] when not (Lane_addon_visibility.storage_input_allowed ~shared_storage e.Lane_addon_instance.visibility) -> Error Lane_addon_visibility.storage_input_error
  | [e, _] when not (Lane_addon_visibility.visibility_covers visibility e.Lane_addon_instance.visibility) ->
      Error "upstream read visibility changed; reattach this consumer before capturing new output"
  | [e, _] when e.Lane_addon_instance.run_id <> run_id -> Error "upstream installation belongs to another run"
  | [e, _] when e.Lane_addon_instance.stopping -> Error "upstream installation is being replaced or removed"
  | [e, _] when e.Lane_addon_instance.seq = 0 -> Error (match Lane_addon_instance.readiness e with
      | Lane_addon_instance.Unready reason -> Lane_addon_instance.unready_message e reason
      | Lane_addon_instance.Ready _ | Lane_addon_instance.Gone -> "upstream installation has no completed output")
  | [e, owner] -> Ok {Lane_addon_sources.installation_id; instance_id=e.Lane_addon_instance.instance_id;
      run_id=e.Lane_addon_instance.run_id; configuration_revision=owner.Lane_addon_retained_binding.revision; package_revision=e.Lane_addon_instance.package.revision;
      outputs=e.Lane_addon_instance.package.outputs;
      observation_seq=e.Lane_addon_instance.seq; output=e.Lane_addon_instance.output; status=status_coverage e}
  | [] -> Error "upstream installation is unavailable"
  | _ -> Error "multiple workers claim the upstream installation"
let wake_dependents m producer =
  producer.Lane_addon_instance.deferred_captures <- String_set.empty;
  Lane_addon_instance.entries m |> List.iter (fun e ->
    if e.Lane_addon_instance.instance_id <> producer.Lane_addon_instance.instance_id && e.Lane_addon_instance.running && not e.Lane_addon_instance.stopping
      && depends_on ~consumer:e ~producer then Lane_addon_instance.wake ~request:Lane_addon_instance.Refresh_sources e)
(* A private read's effect becomes known only after the RPC. A consumer
   that tried to capture meanwhile may have committed an unavailable source.
   Retry only those captures, once the last overlapping call is settled. *)
let resume_captures m producer =
  let waiting = producer.Lane_addon_instance.deferred_captures in
  if not (String_set.is_empty waiting) && machine_ready producer then (
    producer.Lane_addon_instance.deferred_captures <- String_set.empty;
    String_set.iter (fun id -> match Hashtbl.find_opt m.Lane_addon_instance.entries id with
      | Some e when e.Lane_addon_instance.running && not e.Lane_addon_instance.stopping && depends_on ~consumer:e ~producer ->
          Lane_addon_instance.wake ~request:Lane_addon_instance.Refresh_sources e
      | Some _ | None -> ()) waiting)
let finish_tool_call m e count =
  e.Lane_addon_instance.active_tool_calls <- e.Lane_addon_instance.active_tool_calls - count;
  resume_captures m e
