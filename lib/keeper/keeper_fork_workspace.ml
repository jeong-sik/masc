module Paths = Set_util.StringMap
module Path = Keeper_registry_types.Registry_base_path

type claim = unit -> (Keeper_fork_runner.t option, string) result
type offer = runner:Keeper_fork_runner.t -> keeper:string -> event:string -> claim
type cell = (Keeper_fork_runner.t * offer option) option Atomic.t

let cells : cell Paths.t Atomic.t = Atomic.make Paths.empty
let key path = Path.to_string (Path.of_input_exn path)

let installed ~base_path =
  Option.bind (Paths.find_opt (key base_path) (Atomic.get cells)) Atomic.get
;;

let owner_changed ~base_path =
  match Option.bind (Paths.find_opt base_path (Atomic.get cells)) Atomic.get with
  | Some (runner, _) -> Keeper_fork_runner.signal runner
  | None -> ()
;;

let find ~base_path = Option.map fst (installed ~base_path)

let offer_panel ~base_path ~keeper ~event =
  match installed ~base_path with
  | Some (runner, Some offer) -> offer ~runner ~keeper ~event
  | None | Some (_, None) -> (fun () -> Ok None)
;;

let panel_claimed ~base_path ~keeper ~event =
  let store = Option.map Keeper_fork_runner.store (find ~base_path) in
  Keeper_fork_store.panel_claimed store ~directory:(Common.masc_dir_from_base_path ~base_path)
    ~keeper ~event
  |> Result.map_error Keeper_fork_store.describe
;;

let start ?offer ?changed ~sw ~base_path ~prepare hooks =
  Eio.Switch.check sw;
  let path = key base_path in
  let cell = Atomic.make None in
  let rec reserve () =
    let map = Atomic.get cells in
    if Paths.mem path map then Error "a fork supervisor already owns the workspace"
    else if Atomic.compare_and_set cells map (Paths.add path cell map) then Ok ()
    else reserve ()
  in
  let rec remove () =
    let map = Atomic.get cells in
    match Paths.find_opt path map with
    | Some current when current == cell ->
      Atomic.set cell None;
      if not (Atomic.compare_and_set cells map (Paths.remove path map)) then remove ()
    | Some _ | None -> ()
  in
  Result.bind (reserve ()) (fun () ->
    try
      match prepare () with
      | Error detail -> remove (); Error detail
      | Ok store ->
        Eio.Switch.check sw;
        Eio.Switch.on_release sw remove;
        let runner = Keeper_fork_runner.start ?changed ~sw store hooks in
        Atomic.set cell (Some (runner, offer));
        Ok runner
    with exn ->
      let bt = Printexc.get_raw_backtrace () in
      remove ();
      Printexc.raise_with_backtrace exn bt)
;;

let lookup ~keeper runner (completion : Keeper_event_queue.fork_completion) =
  let store = Keeper_fork_runner.store runner in
  Eio_guard.run_in_systhread ~label:"fork-pocket" (fun () ->
    Keeper_fork_store.get store ~keeper ~id:completion.fk_id)
;;

let may_open_alone meta =
  Keeper_lifecycle_gate_env.enabled Reactive meta
  || Keeper_lifecycle_gate_env.enabled Proactive meta
;;

let may_wake ~base_path ~keeper ~trace ~enabled stimulus =
  match Keeper_event_queue.fork_completion stimulus with
  | None -> true
  | Some c ->
    enabled && (match find ~base_path with
     | None -> true
     | Some runner ->
       match lookup ~keeper runner c with
       | Error _ -> true
       | Ok None -> false
       | Ok (Some row) ->
         Result.is_ok (Keeper_fork_join.validate row ~keeper ~trace ~post_id:stimulus.post_id c))
;;

let read_pocket ~config ~keeper ~trace ~post_id (completion : Keeper_event_queue.fork_completion) =
  let ( let* ) = Result.bind in
  let base_path = config.Workspace.base_path in
  let original = Keeper_registry.observe_current_owner ~base_path keeper in
  let* runner =
    find ~base_path |> Option.to_result ~none:"fork supervisor unavailable" in
  let* found = lookup ~keeper runner completion |> Result.map_error Keeper_fork_store.describe in
  let* row = Option.to_result ~none:"fork not found for this Keeper" found in
  let* project = Eio_guard.run_in_systhread ~label:"fork-recall" (fun () ->
    Keeper_fork_join.prepare row ~keeper ~trace ~post_id completion) in
  let basis = match row.input.source with
    | Dialogue _ -> None
    | Thought _ -> Keeper_fork_basis.capture ~config row.input
    | Panel _ | Panel_delivery _ -> Keeper_execution_basis.capture ~base_path ~keeper_name:keeper in
  match original with
  | Some (_,refresh) when Option.is_none (refresh ()) -> Error "fork owner changed during recall"
  | Some _ -> project ~basis
  | None -> project ~basis:None
;;
