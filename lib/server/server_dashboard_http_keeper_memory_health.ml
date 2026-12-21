(** Read-only fleet health for the current Memory OS snapshot. *)

type keeper_health = Keeper_memory_health_snapshot.keeper_health

let health_keeper_ids = Keeper_memory_health_snapshot.health_keeper_ids
let keeper_health = Keeper_memory_health_snapshot.keeper_health
let keeper_health_entry_to_json = Keeper_memory_health_snapshot.keeper_health_entry_to_json
let totals_row = Keeper_memory_health_snapshot.totals_row
let schema = Keeper_memory_health_snapshot.schema

type cached_keeper_health = {
  mutex : Mutex.t;
  mutable generation : int;
  mutable value : keeper_health option;
}

let health_cache : (string * string, cached_keeper_health) Hashtbl.t = Hashtbl.create 16
let health_cache_mutex = Mutex.create ()

(* Every root a writer may name, resolved, to the root the row is cached
   under. Both are resolved when a read registers them, so emptying a row
   from a write signal needs no filesystem lookup. *)
let row_roots : (string, string list) Hashtbl.t = Hashtbl.create 4
let health_reader = ref keeper_health

let health_directory_identity path =
  let abs_path =
    if Filename.is_relative path
    then Filename.concat (Unix.getcwd ()) path
    else path
  in
  Fs_compat.realpath_lenient abs_path

let cache_entry ~keepers_dir keeper_id =
  let key = health_directory_identity keepers_dir, keeper_id in
  Stdlib.Mutex.protect health_cache_mutex (fun () ->
    match Hashtbl.find_opt health_cache key with
    | Some entry -> entry
    | None ->
        let entry = { mutex = Mutex.create (); generation = 0; value = None } in
        Hashtbl.add health_cache key entry;
        entry)

let cached_keeper_health ~config ~keepers_dir keeper_id =
  let entry = cache_entry ~keepers_dir keeper_id in
  let rec read () =
    let cached, generation = Stdlib.Mutex.protect entry.mutex (fun () ->
      entry.value, entry.generation)
    in
    match cached with
    | Some health when health.read_error = None -> health
    | Some _ | None ->
        let health = !health_reader ~config ~keepers_dir keeper_id in
        let current = Stdlib.Mutex.protect entry.mutex (fun () ->
          if entry.generation = generation then begin
            entry.value <- (if health.read_error = None then Some health else None);
            true
          end else
            false)
        in
        if current then health else read ()
  in
  read ()

(* A writer reports the root it wrote under. The Librarian keeps its progress
   and turn records under the runtime root while the row is cached under the
   config root, so the reported root is mapped to the row's own root before
   the row is emptied, or a write under the runtime root leaves the row
   answering what it had. *)
let invalidate_after_write ~keepers_dir ~keeper_id =
  (* An invalidation is a report about a row some read put there. Creating
     the row here instead would leave an entry nobody has read, kept alive
     only by its own invalidation. *)
  let entries =
    Stdlib.Mutex.protect health_cache_mutex (fun () ->
      Hashtbl.find_opt row_roots keepers_dir |> Option.value ~default:[]
      |> List.filter_map (fun root -> Hashtbl.find_opt health_cache (root, keeper_id)))
  in
  List.iter
    (fun entry ->
      Stdlib.Mutex.protect entry.mutex (fun () ->
        entry.generation <- entry.generation + 1;
        entry.value <- None))
    entries
;;

(* A store hook names the directory as its writer spelled it, so the hook
   resolves it before the lookup. The write signals name it resolved already
   and reach [invalidate_after_write] directly. *)
let invalidate_after_store_write ~keepers_dir ~keeper_id =
  invalidate_after_write ~keepers_dir:(health_directory_identity keepers_dir) ~keeper_id
;;

let install_mutex = Mutex.create ()
let active_unsubscribe : (unit -> unit) option ref = ref None

let uninstall_if_current unsubscribe =
  Stdlib.Mutex.protect install_mutex (fun () ->
    match !active_unsubscribe with
    | Some current when current == unsubscribe ->
      current ();
      active_unsubscribe := None
    | Some _ | None -> ())
;;

let install ?sw () =
  let unsubscribe =
    Stdlib.Mutex.protect install_mutex (fun () ->
      Option.iter (fun prev -> prev ()) !active_unsubscribe;
      let unsubscribe =
        Keeper_memory_commit_notifications.subscribe (fun event ->
          invalidate_after_write
            ~keepers_dir:event.keepers_dir
            ~keeper_id:event.keeper_id)
      in
      active_unsubscribe := Some unsubscribe;
      unsubscribe)
  in
  Option.iter
    (fun sw -> Eio.Switch.on_release sw (fun () -> uninstall_if_current unsubscribe))
    sw
;;

let fleet_key ~base_path ~keepers_dir instance_id =
  Printf.sprintf "keeper_memory_health:%d:%s:%s:%s" (String.length base_path) base_path
    (Option.value ~default:"offline" instance_id) keepers_dir
;;

let key_of_binding ~base_path (binding : Keeper_memory_writers.binding) =
  fleet_key ~base_path ~keepers_dir:binding.keepers_dir binding.instance_id
;;

let fleet_cache_key ~base_path =
  key_of_binding ~base_path (Keeper_memory_writers.binding ~base_path)
;;

(* The notifier captures the base and fallback before any store lock.
   A writer can start or be replaced after the subscription is installed.
   Evict the offline answer too, since the same file can outlive its table. *)
let watch_fleet ~base_path ~config_keepers_dir ~runtime_keepers_dir =
  let installed = Keeper_memory_writers.watch_installed ~base_path in
  fun ~keepers_dir ~keeper_id ->
    (* Drop the shared row before sampling the table. A same-path restart
       can have copied that row into its own fleet entry up to this point.
       Starts after the invalidation can only fill from a fresh row. *)
    invalidate_after_write ~keepers_dir ~keeper_id;
    let owner = installed () in
    (* A standalone read may have followed a changed alias after installation.
       The runtime root already indexes each physical row root it has served. *)
    let roots =
      Stdlib.Mutex.protect health_cache_mutex (fun () ->
        Hashtbl.find_opt row_roots runtime_keepers_dir |> Option.value ~default:[])
    in
    let runtime = String.equal keepers_dir runtime_keepers_dir in
    let served = String.equal keepers_dir config_keepers_dir || List.mem keepers_dir roots in
    let active = runtime || match owner with
      | Some current -> String.equal keepers_dir current.keepers_dir
      | None -> served
    in
    if active || served then (
      let offline directory =
        Dashboard_cache.invalidate (fleet_key ~base_path ~keepers_dir:directory None)
      in
      if runtime then (
        if not (List.mem config_keepers_dir roots) then offline config_keepers_dir;
        List.iter offline roots)
      else offline keepers_dir;
      match owner with
      | Some current when active -> Dashboard_cache.invalidate (key_of_binding ~base_path current)
      | Some _ | None -> ());
    active
;;

(* Both answers cache a Keeper's row under the config root, while a writer
   reports the root it wrote under. Register every root that names the same base
   path, or a write under one root finds no entry under the other and the row
   keeps answering the state it had. Kept in one place so the fleet answer and
   the single-row answer cannot drift apart. *)
let register_row_roots ~config ~keepers_dir =
  let row_root = health_directory_identity keepers_dir in
  let runtime_root = health_directory_identity (Workspace.keepers_runtime_dir config) in
  (* An old request can finish registering after a newer one. A runtime
     notice must reach both rows regardless of registration order. *)
  let add root =
    let roots = Option.value ~default:[] (Hashtbl.find_opt row_roots root) in
    if not (List.mem row_root roots) then Hashtbl.replace row_roots root (row_root :: roots)
  in
  Stdlib.Mutex.protect health_cache_mutex (fun () -> add row_root; add runtime_root)
;;

let read_fleet ~base_path (binding : Keeper_memory_writers.binding) () =
  let generated_at = Time_compat.now () in
  let config = Workspace.default_config base_path in
  let keepers_dir = binding.keepers_dir in
  register_row_roots ~config ~keepers_dir;
  let entries =
    health_keeper_ids ~keepers_dir
    |> List.map (cached_keeper_health ~config ~keepers_dir)
    |> List.sort (fun (left : keeper_health) (right : keeper_health) ->
      compare
        (right.snapshot_bytes + right.source_snapshot_bytes)
        (left.snapshot_bytes + left.source_snapshot_bytes))
  in
  let totals = Keeper_memory_health_totals.of_rows (List.map totals_row entries) in
  let writer = Keeper_memory_writer_health.keeper_rows_for_binding ~config binding in
  `Assoc
    [ "schema", `String schema
    ; "generated_at", `Float generated_at
    ; ( "keepers"
      , `List (List.map (keeper_health_entry_to_json ~now:generated_at ~writer) entries) )
    ; "totals", Keeper_memory_health_totals.totals_to_json totals
    ; "alert_summary", Keeper_memory_health_totals.alert_summary_to_json totals
    ]
;;

let fleet_request ~base_path =
  let binding = Keeper_memory_writers.binding ~base_path in
  key_of_binding ~base_path binding, read_fleet ~base_path binding
;;

let keeper_memory_health_http_json ~base_path =
  let _, read = fleet_request ~base_path in
  read ()
;;

(* One Keeper's row, the way the fleet answer carries it under [keepers]. A
   Keeper the fleet answer has no row for, one that left included, answers
   [null]: the answer says so itself, under the same workspace receipt as a
   row, instead of leaving it to a status a proxy could also send. The name is
   matched against the Keepers the fleet would list, so it never names a file
   on its own. *)
let keeper_memory_health_row_http_json ~base_path ~keeper =
  let config = Workspace.default_config base_path in
  let binding = Keeper_memory_writers.binding ~base_path in
  let keepers_dir = binding.keepers_dir in
  let generated_at = Time_compat.now () in
  register_row_roots ~config ~keepers_dir;
  let row =
    if List.exists (String.equal keeper) (health_keeper_ids ~keepers_dir)
    then
      keeper_health_entry_to_json
        ~now:generated_at
        ~writer:(Keeper_memory_writer_health.keeper_rows_for_binding ~config binding)
        (cached_keeper_health ~config ~keepers_dir keeper)
    else `Null
  in
  `Assoc [ "schema", `String schema; "generated_at", `Float generated_at; "keeper", row ]
;;

(* Preserve each store's own revision and evidence rather than synthesizing a
   fleet-wide revision or treating collected claims as independently verified. *)
let workspace_memory_context_http_json = Workspace_memory_context.http_json

module For_testing = struct
  let keeper_health = keeper_health

  let invalidate ~base_path ~keeper =
    invalidate_after_store_write
      ~keepers_dir:(Keeper_memory_writers.binding ~base_path).keepers_dir
      ~keeper_id:keeper
  ;;

  let with_runtime ~keeper_health:reader f =
    let previous_reader = !health_reader in
    Stdlib.Mutex.protect health_cache_mutex (fun () ->
      Hashtbl.reset health_cache;
      Hashtbl.reset row_roots);
    health_reader := reader;
    let restore =
      Keeper_memory_commit_notifications.subscribe (fun event ->
        invalidate_after_write
          ~keepers_dir:event.keepers_dir
          ~keeper_id:event.keeper_id)
    in
    Fun.protect
      ~finally:(fun () ->
        restore ();
        health_reader := previous_reader)
      f
end
