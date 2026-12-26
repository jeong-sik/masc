module By_workspace = Map.Make (String)
module Registry = Runtime_exact_output_registry

type workspace_entry =
  { memory_dir : string
  ; writers : Librarian_writers.t
  ; instance : string
  }

let tables : workspace_entry By_workspace.t Atomic.t = Atomic.make By_workspace.empty
let lifecycle_mutex = Stdlib.Mutex.create ()

let rec update change =
  let before = Atomic.get tables in
  if not (Atomic.compare_and_set tables before (change before)) then update change
;;

let workspace_key ~base_path = Keeper_registry_types.canonical_base_path_exn base_path

let rec canonicalize_path path =
  try Unix.realpath path with
  | Eio.Cancel.Cancelled _ as exn -> raise exn
  | Unix.Unix_error _ | Sys_error _ ->
    let parent = Filename.dirname path in
    if String.equal parent path
    then path
    else Filename.concat (canonicalize_path parent) (Filename.basename path)
;;

type binding =
  { keepers_dir : string
  ; table : Librarian_writers.t option
  ; instance_id : string option
  }

let lookup key =
  Option.map (fun entry -> entry.memory_dir, entry.writers)
    (By_workspace.find_opt key (Atomic.get tables))
;;

module Binding = Keeper_memory_budget_laws.Binding

let pair keepers_dir owner =
  { keepers_dir
  ; table = Option.map (fun entry -> entry.writers) owner
  ; instance_id = Option.map (fun entry -> entry.instance) owner
  }
;;

let binding ~base_path =
  let entry = By_workspace.find_opt (workspace_key ~base_path) (Atomic.get tables) in
  let keepers_dir, owner =
    Binding.pick (Option.map (fun row -> row.memory_dir, row) entry) (fun () ->
      canonicalize_path (Config_dir_resolver.keepers_dir_for_base_path ~base_path))
  in
  pair keepers_dir owner
;;

let watch_installed ~base_path =
  let key = workspace_key ~base_path in
  fun () ->
    Option.map (fun entry -> pair entry.memory_dir (Some entry))
      (By_workspace.find_opt key (Atomic.get tables))
;;

let current ~base_path held =
  let now = binding ~base_path in
  Binding.stable String.equal ( == ) (held.keepers_dir, held.table) (now.keepers_dir, now.table)
;;

module Render = Keeper_memory_os_render

let molt_table (location : Render.location) keeper_id =
  let workspace = workspace_key ~base_path:location.base_path in
  let directory = location.keepers_dir in
  Keeper_memory_budget_laws.Routing.select String.equal lookup
    Librarian_writers.accepts_molt workspace directory keeper_id
;;

let unavailable origin ~keeper_id =
  match (origin : Render.origin) with
  | Writer_commit -> None
  | Source_proposal location ->
    (match molt_table location keeper_id with
     | None -> Some Render.Receiver_uninstalled
     | Some writers ->
       if Librarian_writers.is_stopped writers keeper_id
       then Some Render.Receiver_stopped
       else None)
;;

let request location ~keeper_id (budget : Render.facts_budget) =
  match molt_table location keeper_id with
  | None -> false
  | Some writers ->
    Librarian_writers.request_molt writers keeper_id
      ~trigger:(Memory_growth_molt_requested
                  { current_bytes = budget.total_bytes; threshold_bytes = budget.maximum_bytes })
;;

let start ~sw ~ask ~ask_room ~start_turn_log ~(config : Workspace.config) =
  let base_path = config.base_path in
  let key = workspace_key ~base_path in
  let memory_dir =
    canonicalize_path (Config_dir_resolver.keepers_dir_for_base_path ~base_path)
  in
  let turns_dir = Workspace.keepers_runtime_dir config in
  let table =
    Librarian_writers.create
      ~sw
      ~now:Time_compat.now
      ~registered:(fun keeper -> Keeper_registry.is_registered ~base_path keeper)
      ~place:(fun keeper_id -> { memory_dir; turns_dir; keeper_id })
      ~stores:(fun keeper_name ->
        { session_dir = (fun ~session -> Keeper_types_support.keeper_session_dir config session)
        ; base_path
        ; keeper_name
        })
      ~ask
      ~ask_room
      ~start_turn_log
  in
  Librarian_writers.set_world_promotions_callback table
    (Some
       (fun ~keeper_id promotions ->
          World_memory.promote_from_librarian ~base_path ~keeper_id promotions));
  let instance = Random_id.uuid_v7 () in
  Stdlib.Mutex.protect lifecycle_mutex (fun () ->
    update (By_workspace.add key { memory_dir; writers = table; instance });
    Keeper_compaction.set_on_epoch_committed
      (Some
         (fun ~keepers_dir ~keeper_id (anchor : Keeper_compaction.compaction_anchor) ->
            let target_dir = canonicalize_path keepers_dir in
            By_workspace.iter
              (fun (_ : string) entry ->
                 if String.equal entry.memory_dir target_dir
                 then
                   Librarian_writers.compaction_epoch_advanced entry.writers keeper_id
                     ~epoch_id:anchor.epoch_id)
              (Atomic.get tables)));
    Render.set_molt_receiver (Some { unavailable; request }));
  (* A later start may have replaced this table; only its own entry goes. *)
  Eio.Switch.on_release sw (fun () ->
    Stdlib.Mutex.protect lifecycle_mutex (fun () ->
      update (fun tables ->
        match By_workspace.find_opt key tables with
        | Some current when current.writers == table -> By_workspace.remove key tables
        | Some _ | None -> tables);
      if By_workspace.is_empty (Atomic.get tables)
      then (
        Keeper_compaction.set_on_epoch_committed None;
        Render.set_molt_receiver None)));
  table
;;

let find ~base_path =
  Option.map (fun entry -> entry.writers) (By_workspace.find_opt (workspace_key ~base_path) (Atomic.get tables))
;;

let registered ~base_path =
  List.map
    (fun (entry : Keeper_registry.registry_entry) -> entry.name)
    (Keeper_registry.all ~base_path ())
;;

let pulse ~base_path =
  let reading = Runtime_account_access.read_once () in
  let is_operators name =
    match Runtime_account_access.engine_keeper_admission_of reading name with
    | Registered_operator_keeper -> true
    | Active_person_keeper _ | Owner_disabled _ | Unregistered_keeper | Authz_uncertain -> false
  in
  Option.iter
    (fun writers ->
       Librarian_writers.pulse writers (List.filter is_operators (registered ~base_path)))
    (find ~base_path)
;;

(* The lane value under the registry published now. A registry that is
   being replaced is not read: the end of the replacement signals the lane
   (§9.5). *)
let declare ~prompt ~answer_schemas writers =
  let undeclared reason =
    Log.Keeper.warn "librarian memory lane has no value: %s" reason;
    Librarian_writers.declaration_changed writers None
  in
  match Registry.current () with
  | Error Publication_busy -> ()
  | Error
      (( Registry_not_published | Replacement_base_changed | Duplicate_lane_id _ | Empty_lane _
       | Blank_lane_slot _ | Duplicate_lane_slot _ | Invalid_lane_slot _
       | Required_lane_unavailable _ | Required_lane_disabled _
       | Resolver_snapshot_rejected _ | Targets_refused _ ) as error) ->
    undeclared (Registry.publication_error_to_string error)
  | Ok registry ->
    (match Librarian_memory_lane.resolve ~prompt ~answer_schemas registry with
     | Ok (value, resolved) ->
       Librarian_writers.declaration_changed writers (Some { value; resolved })
     | Error why -> undeclared (Librarian_memory_lane.show_unavailable why))
;;

let follow_enabled_lane ~sw ~prompt ~answer_schemas writers =
  (* The registry calls back outside its mutex, from any domain, and the
     callback only signals. Signals that come while a value is being sent
     are one change. *)
  let lane_revision = Atomic.make 0 in
  let lane_moved = Eio.Condition.create () in
  let unsubscribe =
    Registry.subscribe_lane_changes ~lane_id:Librarian_memory_lane.lane_id (fun () ->
      Atomic.incr lane_revision;
      Eio.Condition.broadcast lane_moved)
  in
  Eio.Switch.on_release sw unsubscribe;
  let await_lane_change ~after =
    Eio.Condition.loop_no_mutex lane_moved (fun () ->
      let current = Atomic.get lane_revision in
      if current > after then Some current else None)
  in
  (* Both revisions are read before the value is: a publication after that
     read wakes the next wait at once. *)
  let rec follow ~catalogue ~lane =
    declare ~prompt ~answer_schemas writers;
    let catalogue, lane =
      Eio.Fiber.first
        (fun () -> Runtime.await_catalogue_change ~after:catalogue, lane)
        (fun () -> catalogue, await_lane_change ~after:lane)
    in
    follow ~catalogue ~lane
  in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    follow ~catalogue:(Runtime.catalogue_revision ()) ~lane:(Atomic.get lane_revision))
;;

let follow_declaration ~sw ~prompt ~answer_schemas writers =
  (* The switch is read at boot. A closed turn and the maintenance pulse
     can both wake a writer without a working-context signal. Keep its store
     available for direct writes, but give it no model to ask in either case. *)
  match Env_config.KeeperMemoryOs.librarian_config_state () with
  | Disabled -> Librarian_writers.declaration_changed writers None
  | Invalid ->
    Log.Keeper.warn "invalid %s setting at startup, automatic memory reading is off"
      Env_config.KeeperMemoryOs.librarian_toml_key;
    Librarian_writers.declaration_changed writers None
  | Enabled -> follow_enabled_lane ~sw ~prompt ~answer_schemas writers
;;
