module Snapshot = Keeper_memory_health_snapshot
module Writer = Keeper_memory_writer_health

type cached_keeper_health = {
  mutex : Mutex.t;
  mutable generation : int;
  mutable value : Snapshot.keeper_health option;
}

let health_cache : (string * string, cached_keeper_health) Hashtbl.t = Hashtbl.create 16
let health_cache_mutex = Mutex.create ()

(* Every root a writer may name, resolved, to the root the row is cached
   under. Both are resolved when a read registers them, so emptying a row
   from a write signal needs no filesystem lookup. *)
let row_roots : (string, string list) Hashtbl.t = Hashtbl.create 4
let health_reader = ref Snapshot.keeper_health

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
    | Some health when Option.is_none health.read_error -> health
    | Some _ | None ->
        let health = !health_reader ~config ~keepers_dir keeper_id in
        let current = Stdlib.Mutex.protect entry.mutex (fun () ->
          if entry.generation = generation then begin
            entry.value <- (if Option.is_none health.read_error then Some health else None);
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

(* The notifier captures the base and fallback before any store lock.
   A writer can start or be replaced after the subscription is installed. *)
let watch_fleet ~base_path ~config_keepers_dir ~runtime_keepers_dir =
  let installed = Keeper_memory_writers.watch_installed ~base_path in
  fun ~keepers_dir ~keeper_id ->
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
    runtime || match owner with
      | Some current -> String.equal keepers_dir current.keepers_dir
      | None -> served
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

type row =
  { health : Snapshot.keeper_health
  ; writer : Writer.keeper_writer
  }

type 'rows reading =
  { generated_at : float
  ; rows : 'rows
  }

(* The rows of the Keepers [select] keeps from those the fleet has. One
   binding and one clock reading serve the whole answer. *)
let read ~base_path ~select =
  let config = Workspace.default_config base_path in
  let binding = Keeper_memory_writers.binding ~base_path in
  let keepers_dir = binding.keepers_dir in
  let generated_at = Time_compat.now () in
  register_row_roots ~config ~keepers_dir;
  let healths =
    Snapshot.health_keeper_ids ~keepers_dir
    |> List.filter select
    |> List.map (cached_keeper_health ~config ~keepers_dir)
  in
  let writer = Writer.keeper_writer ~config binding in
  { generated_at
  ; rows =
      List.map
        (fun (health : Snapshot.keeper_health) -> { health; writer = writer health.keeper_id })
        healths
  }
;;

let stored_bytes { health; writer = (_ : Writer.keeper_writer) } =
  health.snapshot_bytes + health.source_snapshot_bytes
;;

let read_fleet ~base_path =
  let reading = read ~base_path ~select:(Fun.const true) in
  { reading with
    rows =
      List.sort
        (fun left right -> Int.compare (stored_bytes right) (stored_bytes left))
        reading.rows
  }
;;

(* The name is matched against the Keepers the fleet would list, so it never
   names a file on its own. *)
let read_row ~base_path ~keeper =
  let { generated_at; rows } = read ~base_path ~select:(String.equal keeper) in
  { generated_at; rows = List.nth_opt rows 0 }
;;

let totals rows =
  Keeper_memory_health_totals.of_rows
    (List.map (fun { health; writer = (_ : Writer.keeper_writer) } -> Snapshot.totals_row health) rows)
;;

let row_json ~now { health; writer } =
  Snapshot.keeper_health_entry_to_json ~now ~writer:(Writer.keeper_writer_to_json writer) health
;;

let fleet_to_json { generated_at; rows } =
  let totals = totals rows in
  `Assoc
    [ "schema", `String Snapshot.schema
    ; "generated_at", `Float generated_at
    ; "keepers", `List (List.map (row_json ~now:generated_at) rows)
    ; "totals", Keeper_memory_health_totals.totals_to_json totals
    ; "alert_summary", Keeper_memory_health_totals.alert_summary_to_json totals
    ]
;;

(* A Keeper without a row answers [null] under the same schema as a row,
   instead of leaving it to a status a proxy could also send. *)
let row_to_json { generated_at; rows = row } =
  `Assoc
    [ "schema", `String Snapshot.schema
    ; "generated_at", `Float generated_at
    ; "keeper", Option.fold ~none:`Null ~some:(row_json ~now:generated_at) row
    ]
;;

module For_testing = struct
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
