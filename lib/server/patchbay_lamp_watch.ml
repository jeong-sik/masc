module Input = Server_observation_input

(* [Patchbay_group_rosters.keeper_status] reads the Keeper's registry entry, its
   shutdown fence and its event queue, and [Patchbay_keeper_delivery.cable_turns] the
   entry's turn observation. A turn's start and finish change that observation
   and send only [Composite]
   ([Keeper_registry_setup.mark_turn_started], [Keeper_registry.mark_turn_finished]).
   The status also reads the message a queued channel row names, which is
   logged before its row is queued, and the cable that brought a post calling
   the owner. A patch saved from a Patchbay screen announces itself to the open
   racks. One that was imported with other settings, or changed in its file by
   hand, moves a lamp at the next input. *)
let can_move_a_lamp : Input.t -> bool = function
  | Input.Keeper
      {
        keeper = _;
        change =
          ( Phase _ | Row | Composite | Turn | Event_queue
          | Waiting_inventory Keeper_waiting_inventory_broadcast.Event_queue );
      } ->
      true
  | Keeper
      {
        keeper = _;
        change =
          ( Turn_preview | Chat | Native_tasks | Child_content
          | Memory_journal | Async_requests | Asks | Tool_approval_waits
          | Tool_approval_mode
          | Waiting_inventory
              Keeper_waiting_inventory_broadcast.(
                Chat_operation | Approval_count | Approval_detail) );
      } ->
      false
  | Every_keeper_row -> true
  | Dataset _ | Chat_operation _ | Gate _ | Connector _ | Store _
  | Agent_core _ | Telemetry_sample | Telemetry_gap | Keeper_tool_call _
  | Keeper_approval_audit _ | Workspace_agent_signal _ ->
      false

(* A registry entry's flags carry the canonical base path the entry was
   admitted with ([Keeper_registry_setup.register_with_state_result]). *)
let follow_wake_flags ~sw ~base_path signal =
  match Config_dir_resolver.canonical_base_path base_path with
  | Error (_ : Config_dir_resolver.canonical_base_path_error) ->
      (* The registry refuses this path ([Registry_base_path.of_input_exn]),
         so no flag belongs to it. *)
      ()
  | Ok own ->
      let remove =
        Keeper_wake_flag.subscribe (fun ~base_path:owner ~keeper:(_ : string) ->
            if String.equal owner own then signal ())
      in
      Eio.Switch.on_release sw remove

let equal_member_status (a : Patchbay_engine.member_status)
    (b : Patchbay_engine.member_status) =
  match (a, b) with
  | Patchbay_engine.Member_idle, Patchbay_engine.Member_idle
  | Patchbay_engine.Member_busy, Patchbay_engine.Member_busy
  | Patchbay_engine.Member_stopped, Patchbay_engine.Member_stopped ->
      true
  | ( Patchbay_engine.Member_idle,
      (Patchbay_engine.Member_busy | Patchbay_engine.Member_stopped) )
  | ( Patchbay_engine.Member_busy,
      (Patchbay_engine.Member_idle | Patchbay_engine.Member_stopped) )
  | ( Patchbay_engine.Member_stopped,
      (Patchbay_engine.Member_idle | Patchbay_engine.Member_busy) ) ->
      false

let equal_member (name_a, status_a) (name_b, status_b) =
  String.equal name_a name_b && equal_member_status status_a status_b

let equal_roster (a : Patchbay_engine.group_roster)
    (b : Patchbay_engine.group_roster) =
  Patchbay_first_class.equal_slug a.Patchbay_engine.group_id
    b.Patchbay_engine.group_id
  && List.equal equal_member a.Patchbay_engine.members
       b.Patchbay_engine.members

type lamps = {
  rosters : Patchbay_engine.group_roster list;
  cable_turns : (string * Patchbay_keeper_delivery.cable_turn) list;
}

let equal_cable_turn (name_a, (a : Patchbay_keeper_delivery.cable_turn))
    (name_b, (b : Patchbay_keeper_delivery.cable_turn)) =
  String.equal name_a name_b
  && Float.equal a.turn_started_at b.turn_started_at
  && List.equal String.equal a.event_ids b.event_ids

let equal_lamps a b =
  List.equal equal_roster a.rosters b.rosters
  && List.equal equal_cable_turn a.cable_turns b.cable_turns

(* One read resolves the workspace's config folder, then goes over every
   group's members and their queues. *)
let read_on_pool read =
  Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ read

let watch ~sw ~clock ~changes ~read ~announce =
  let last = Last_announced.create ~equal:equal_lamps () in
  let interval_s = Server_observation_retry.initial_delay_s in
  let config =
    {
      (Proactive_refresh.default_config ~label:"patchbay lamps" ~interval_s) with
      change_read_spacing_s = interval_s;
    }
  in
  Proactive_refresh.start_on_change ~sw ~clock ~changes ~config
    ~compute:(fun () -> read_on_pool read)
    ~on_result:(fun lamps ->
      match Last_announced.offer last lamps ~announce with
      | Last_announced.Announced | Unchanged | Not_sent (_ : exn) -> ())

let install ~state ~sw ~clock =
  Server_observation_refresh.install_scoped ~state ~sw
    ~install:(fun ~scope ~sw ~is_current ->
      let config = scope.Mcp_server.config in
      let base_path = config.base_path in
      let changes = Eio.Stream.create 1 in
      let mutex = Stdlib.Mutex.create () in
      let signal () =
        Stdlib.Mutex.protect mutex (fun () ->
            if Eio.Stream.is_empty changes then Eio.Stream.add changes ())
      in
      Input.subscribe ~sw ~base_path
        ~observer_instance_id:(Server_observer_scope.instance_id scope)
        (fun input -> if can_move_a_lamp input then signal ());
      follow_wake_flags ~sw ~base_path signal;
      watch ~sw ~clock ~changes
        ~read:(fun () ->
          let config_root =
            (Config_dir_resolver.resolve_for_base_path ~base_path).config_root
              .path
          in
          {
            rosters = Patchbay_group_rosters.load_rosters ~base_path ~config_root;
            cable_turns = Patchbay_keeper_delivery.cable_turns ~base_path;
          })
        ~announce:(fun () ->
          if is_current () then
            Workspace_dataset_event.try_announce Workspace_dataset_event.Patchbay
          else Ok ()))
