let observed_mu = Stdlib.Mutex.create ()

(* The pending inputs the last committed pass was shown, beside the
   working-context version that pass wrote and how many stores it could not read.
   A snapshot stores only the sources its pockets reference, and a pass that
   could not read one store keeps history it cannot confirm settled, so the
   stored references can differ from the pending ones on every capture while
   nothing changed. Compared against this record instead, an unchanged
   capture ends without a model call; a pass is still needed once the
   inputs change, a pocket needs reconsideration, or a store unread at the
   last pass can be read. The record lives in this process's memory only:
   another writer's version or a restart falls back to the stored
   references, at the cost of at most one pass. *)
type observed_inputs =
  { version : Keeper_librarian_context.version
  ; references : string list
  ; unreadable_stores : int
      (** How many stores the capture could not read. A store read again
          may settle sources the snapshot still holds, so fewer unreadable
          stores than last time asks for a pass. Counted, not compared by
          their failure text. *)
  }

let observed_inputs : ((string * string), observed_inputs) Hashtbl.t = Hashtbl.create 16

let context_references (sources : Keeper_librarian_context.source list) =
  List.map (fun (s : Keeper_librarian_context.source) -> s.reference) sources
  |> List.sort String.compare
;;

let remember ~keepers_dir ~keeper_name
    (working_context : Keeper_librarian_context.input) version =
  let observed =
    { version
    ; references = context_references working_context.sources
    ; unreadable_stores = List.length working_context.unavailable
    }
  in
  Stdlib.Mutex.protect observed_mu (fun () ->
    Hashtbl.replace observed_inputs (keepers_dir, keeper_name) observed)
;;

let needed ~keepers_dir ~keeper_name
    (working_context : Keeper_librarian_context.input) =
  let references = context_references working_context.sources in
  match working_context.previous with
  | None -> references <> []
  | Some snapshot ->
    let needs_reconsideration = List.exists (fun (p : Keeper_librarian_context.pocket) ->
      p.completeness = Keeper_librarian_context.Needs_reconsideration) snapshot.pockets in
    let observed = Stdlib.Mutex.protect observed_mu (fun () ->
      Hashtbl.find_opt observed_inputs (keepers_dir, keeper_name)) in
    let changed = match observed with
      | Some observed when observed.version = Keeper_librarian_context.version snapshot ->
        references <> observed.references
        || List.length working_context.unavailable < observed.unreadable_stores
      | Some _ | None -> references <> context_references snapshot.sources in
    (* A mixed pocket can disappear from the model's view without a
       version change. Its surviving live members need fresh context.
       Do not re-request work solely for unselected or historical rows. *)
    let module Keys = Set_util.StringSet in
    let known = lazy (Keys.of_list (context_references snapshot.sources)) in
    let covered = lazy (
      List.fold_left (fun set (p : Keeper_librarian_context.pocket) ->
        if p.completeness = Current
        then List.fold_left (fun set k -> Keys.add k set) set p.sources
        else set) Keys.empty snapshot.pockets) in
    Keeper_working_context_laws.needed changed needs_reconsideration
      (fun k -> Keys.mem k (Lazy.force known))
      (fun k -> Keys.mem k (Lazy.force covered))
      references
;;

let goal_context_for_task ~config = function
  | None -> Keeper_librarian.No_task
  | Some task ->
    let task_id = Keeper_id.Task_id.to_string task in
    let open Result.Syntax in
    let criteria =
      let* links = Workspace_goal_index.read_goal_task_links_authoritative_r config in
      let ids =
        List.filter_map
          (fun (goal_id, tasks) -> if List.mem task_id tasks then Some goal_id else None)
          links
      in
      let* goals_by_id =
        Result.map_error Goal_store.unavailable_to_string
          (Goal_store.load_goals_by_id_result config)
      in
      let rec loop acc = function
        | [] -> Ok (List.rev acc)
        | id :: rest ->
          (match Goal_store.Goal_id_map.find_opt id goals_by_id with
           | None -> Error ("Linked Goal is missing: " ^ id)
           | Some goal ->
             loop ((id, goal.phase, Goal_store.criterion_of_goal goal) :: acc) rest)
      in
      loop [] ids
    in
    Keeper_librarian.Task_goals { task_id; criteria }
;;

(* The pass organizes the inputs pending now, with no turn range, so the
   Keeper's current task is the task these inputs belong to. It organizes
   pending sources only and reads no Memory, so its input carries no current
   selection. *)
let input ~config ~keeper_id ~(meta : Keeper_meta_contract.keeper_meta)
    ~working_context : Keeper_librarian.input =
  { keeper_id
  ; turn_ref = Ids.Turn_ref.make
      ~trace_id:(Keeper_id.Trace_id.to_string meta.runtime.trace_id)
      ~absolute_turn:meta.runtime.last_turn_id
  ; goal_context =
      Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
        goal_context_for_task ~config meta.current_task_id)
  ; keeper_instructions = meta.instructions
  ; working_context }

exception Blank_keeper_name

let with_owner ~(workspace : Keeper_working_context_signal.workspace) ~keeper_name f =
  match Keeper_owner_projection.lookup_for_base_path ~base_path:workspace.base_path ~keeper_name with
  | Owner_projection { meta = Some meta; stopping = false } -> f meta
  | Owner_absent
  | Owner_projection { meta = None; _ }
  | Owner_projection { stopping = true; _ } -> ()
;;

let is_operator_keeper_or_single_user keeper_name =
  match Runtime_account_access.engine_keeper_admission keeper_name with
  | Runtime_account_access.Registered_operator_keeper -> true
  | Runtime_account_access.Active_person_keeper _
  | Runtime_account_access.Owner_disabled _
  | Runtime_account_access.Unregistered_keeper
  | Runtime_account_access.Authz_uncertain -> false
;;

let settle_confirmed_empty_if_needed ~base_path ~keepers_dir ~keeper_name
    (captured : Keeper_librarian_context_io.captured) =
  if not (captured.pending_queue_empty && captured.stored_has_pockets) then Ok false
  else
    let chat_path =
      Keeper_chat_operation_store.path_for_keeper
        ~keepers_runtime_dir:(Common.keepers_runtime_dir_of_base ~base_path)
        ~keeper_name
    in
    let confirm_empty () =
      match Keeper_registry_event_queue.pending_selections_result ~base_path keeper_name with
      | Error _ | Ok (_ :: _) -> false
      | Ok [] ->
        (match Keeper_chat_operation_inspection.inspect_pending_inputs ~path:chat_path with
         | Ok (Some []) -> true
         | Ok (Some (_ :: _) | None) | Error _ -> false)
    in
    match
      Keeper_librarian_context.settle_empty_if
        ?execution_basis:captured.input.execution_basis
        ~keepers_dir
        ~keeper_id:keeper_name
        ~expected_version:captured.stored_version
        ~confirm_empty
        ()
    with
    | Error detail -> Error detail
    | Ok None -> Ok false
    | Ok (Some settled) ->
      (* Do not publish/retain an empty artifact blob; Recall.render reads
         Context directly, sees Nothing_stored, and retires any prior pin. *)
      remember ~keepers_dir ~keeper_name captured.input
        (Keeper_librarian_context.version settled);
      Ok true
;;

let run_for_workspace ~(workspace : Keeper_working_context_signal.workspace) ~keeper_name ~keeper_id =
  let state =
    if is_operator_keeper_or_single_user keeper_name
    then Env_config.KeeperMemoryOs.librarian_config_state ()
    else Env_config.KeeperMemoryOs.Disabled
  in
  match state with
  | Disabled | Invalid -> ()
  | Enabled ->
    with_owner ~workspace ~keeper_name (fun meta ->
      let base_path = workspace.input_base_path in
      let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
      let captured =
        Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
          Keeper_librarian_context_io.capture_with_queue_state ~base_path ~keepers_dir ~keeper_name)
      in
      if captured.pending_queue_empty
      then (
        match
          Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
            settle_confirmed_empty_if_needed ~base_path ~keepers_dir ~keeper_name captured)
        with
        | Ok _ -> ()
        | Error detail ->
          Log.Keeper.warn ~keeper_name
            "working context empty-queue settlement failed: %s" detail)
      else if needed ~keepers_dir ~keeper_name captured.input
      then
        Keeper_librarian_runtime.run_best_effort
          ~on_context_committed:(remember ~keepers_dir ~keeper_name captured.input)
          ~base_path
          ~keepers_dir
          ~keeper_id:keeper_name
          (input ~config:(Workspace.default_config base_path) ~keeper_id ~meta
             ~working_context:captured.input))
;;

let run ~base_path ~keeper_name ~keeper_id =
  run_for_workspace ~workspace:(Keeper_working_context_signal.workspace_of_input base_path)
    ~keeper_name ~keeper_id
;;

module Prompt_gate = struct
  type key =
    { workspace : Keeper_working_context_signal.workspace
    ; keeper_name : string
    }

  let equal_key a b =
    let module Path = Keeper_registry_types.Registry_base_path in
    String.equal (Path.to_string a.workspace.base_path) (Path.to_string b.workspace.base_path)
    && String.equal a.keeper_name b.keeper_name
  ;;

  (* [Awaiting_prompts] holds each Keeper signalled before the prompt registry
     was pinned, once, oldest first. *)
  type state =
    | Awaiting_prompts of key list
    | Prompts_ready

  type t =
    { mu : Stdlib.Mutex.t
    ; mutable state : state
    }

  type admission =
    | Dispatch_now
    | Deferred_until_prompts_ready

  let create () = { mu = Stdlib.Mutex.create (); state = Awaiting_prompts [] }

  let admit t ~workspace ~keeper_name =
    Stdlib.Mutex.protect t.mu (fun () ->
      match t.state with
      | Prompts_ready -> Dispatch_now
      | Awaiting_prompts pending ->
        let key = { workspace; keeper_name } in
        if not (List.exists (equal_key key) pending)
        then t.state <- Awaiting_prompts (pending @ [ key ]);
        Deferred_until_prompts_ready)
  ;;

  (* Flips the gate and hands back the deferred Keepers exactly once. A signal
     racing the flip either joined [pending] before it, and is returned here,
     or reads [Prompts_ready] after it and dispatches itself. *)
  let open_ t =
    Stdlib.Mutex.protect t.mu (fun () ->
      match t.state with
      | Prompts_ready -> []
      | Awaiting_prompts pending ->
        t.state <- Prompts_ready;
        pending)
  ;;
end

let submit ~(workspace : Keeper_working_context_signal.workspace) ~keeper_name work =
  (* A signal can come from an HTTP or IO domain. Only the short submission
     crosses to the root switch owner; the model call is detached. *)
  Eio_context.run_on_owner_domain (fun () ->
    let (_ : Keeper_memory_lane.outcome) =
      Keeper_memory_lane.submit_for_base_path ~base_path:workspace.base_path ~keeper_name work
    in
    ())
;;

let dispatch ~workspace ~keeper_name =
  submit ~workspace ~keeper_name (fun () ->
    match Keeper_identity.Keeper_id.of_string keeper_name with
    | Some keeper_id -> run_for_workspace ~workspace ~keeper_name ~keeper_id
    | None -> raise Blank_keeper_name)
;;

let gated_signal gate ~dispatch ~workspace ~keeper_name =
  match Prompt_gate.admit gate ~workspace ~keeper_name with
  | Prompt_gate.Dispatch_now -> dispatch ~workspace ~keeper_name
  | Prompt_gate.Deferred_until_prompts_ready -> ()
;;

let open_gate gate ~dispatch =
  List.iter
    (fun ({ workspace; keeper_name } : Prompt_gate.key) -> dispatch ~workspace ~keeper_name)
    (Prompt_gate.open_ gate)
;;

let gate = Prompt_gate.create ()

let install () =
  Keeper_working_context_signal.install_scoped (fun ~workspace ~keeper_name ->
    if not (is_operator_keeper_or_single_user keeper_name)
    then ()
    else (
      match Env_config.KeeperMemoryOs.librarian_config_state () with
      | Disabled | Invalid -> ()
      | Enabled -> gated_signal gate ~dispatch ~workspace ~keeper_name))
;;

let prompts_ready ~prompt_markdown_dir =
  Log.Keeper.info
    "working-context pass: prompt registry pinned at %s; releasing deferred signals"
    prompt_markdown_dir;
  open_gate gate ~dispatch
;;

module For_testing = struct
  type gate = Prompt_gate.t

  let create_gate = Prompt_gate.create

  let raw_dispatch dispatch ~(workspace : Keeper_working_context_signal.workspace) ~keeper_name =
    dispatch ~base_path:workspace.input_base_path ~keeper_name
  ;;

  let signal gate ~dispatch ~base_path ~keeper_name =
    gated_signal gate ~dispatch:(raw_dispatch dispatch)
      ~workspace:(Keeper_working_context_signal.workspace_of_input base_path) ~keeper_name
  ;;

  let open_gate gate ~dispatch = open_gate gate ~dispatch:(raw_dispatch dispatch)

  let dispatch_with_owner ~workspace ~keeper_name on_owner =
    submit ~workspace ~keeper_name (fun () -> with_owner ~workspace ~keeper_name on_owner)
  ;;

  let settle_confirmed_empty_if_needed = settle_confirmed_empty_if_needed
end
