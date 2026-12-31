type guest_profile =
  | Docker_guest
  | Micro_vm_guest

type runtime_binding =
  { runtime : Keeper_turn_sandbox_runtime.t
  ; guest_profile : guest_profile
  ; network_mode : Keeper_types_profile_sandbox.network_mode
  ; microvm_backend : Keeper_microvm_backend.t option
  ; image : (string, Keeper_sandbox_image_resolver.error) result
  }

type resolve_result =
  | Runtime of runtime_binding
  | No_factory
  | Remote_ssh_profile

type t = {
  config : Workspace.config;
  meta : Keeper_meta_contract.keeper_meta;
  default_network_override : Keeper_types_profile_sandbox.network_mode option;
  cache :
    ((bool * string * string), Keeper_turn_sandbox_runtime.t) Hashtbl.t;
  mutable make_runtime :
    (network_mode:Keeper_types_profile_sandbox.network_mode -> Keeper_turn_sandbox_runtime.t) option;
      (** Resolved under [mutex] on the first guest request. *)
  mutex : Eio.Mutex.t;
}

let create ?default_network_override
    ~(config : Workspace.config) ~(meta : Keeper_meta_contract.keeper_meta) () =
  {
    config;
    meta;
    default_network_override;
    cache = Hashtbl.create 4;
    make_runtime = None;
    mutex = Eio.Mutex.create ();
  }

let with_lock (t : t) f =
  Eio.Mutex.lock t.mutex;
  Fun.protect ~finally:(fun () -> Eio.Mutex.unlock t.mutex) f

let strip_trailing_slashes = Env_config_core.strip_trailing_slashes

let normalize p =
  Keeper_alerting_path.normalize_path_for_check p
  |> strip_trailing_slashes

(* A second working directory can need a separate runtime in the same turn.
   Both use the image and resource settings of the first guest request. *)
let turn_builder (t : t) =
  match t.make_runtime with
  | Some build -> build
  | None ->
    let image = Keeper_turn_sandbox_runtime.resolved_image ~config:t.config t.meta in
    let build =
      Keeper_turn_sandbox_runtime.prepare_turn ~config:t.config ~meta:t.meta ~image
    in
    t.make_runtime <- Some build;
    build

let in_playground_of_cwd (t : t) ~meta ~cwd =
  let host_root =
    Keeper_sandbox.host_root_abs_of_meta ~config:t.config meta
    |> normalize
  in
  let cwd_norm = normalize cwd in
  String.equal cwd_norm host_root
  || String.starts_with ~prefix:(host_root ^ "/") cwd_norm

let execution_profile (t : t) =
  let profile, network = Keeper_sandbox_runner.effective_sandbox_profile ~meta:t.meta in
  profile, Option.value t.default_network_override ~default:network

let resolve (t : t) ~cwd =
  with_lock t (fun () ->
    let meta = t.meta in
    let in_playground = in_playground_of_cwd t ~meta ~cwd in
    let effective_profile, actual_network = execution_profile t in
    let resolve_guest guest_profile =
      let host_root =
        Keeper_sandbox.host_root_abs_of_meta ~config:t.config meta
        |> normalize
      in
      let key =
        ( in_playground
        , Keeper_types_profile_sandbox.network_mode_to_string actual_network
        , host_root )
      in
      (* The runtime boots a microVM on the backend of the meta it is created
         from, which is this one, so the binding reads the same field. *)
      let microvm_backend =
        match guest_profile with
        | Micro_vm_guest -> meta.Keeper_meta_contract.microvm_backend
        | Docker_guest -> None
      in
      let bind runtime =
        let image = Keeper_turn_sandbox_runtime.image runtime in
        Runtime
          { runtime; guest_profile; network_mode = actual_network; microvm_backend; image }
      in
      match Hashtbl.find_opt t.cache key with
      | Some runtime -> bind runtime
      | None ->
        let runtime = turn_builder t ~network_mode:actual_network in
        Hashtbl.add t.cache key runtime;
        bind runtime
    in
    match effective_profile with
    (* Callers must not read this as "host execution is fine". Guest
       consumers fail closed on this constructor; SSH dispatch has its own
       path. *)
    | Keeper_types_profile_sandbox.Remote_ssh -> Remote_ssh_profile
    (* Both guest profiles share the runtime value; the runtime itself
       branches on [meta.sandbox_profile] for every CLI it builds (start,
       exec, inspect, stop), so a VM keeper's commands run under Apple's
       [container] and are never handed to docker (#31225, #31178). *)
    | Keeper_types_profile_sandbox.Micro_vm -> resolve_guest Micro_vm_guest
    | Keeper_types_profile_sandbox.Docker -> resolve_guest Docker_guest)

let resolve_opt t_opt ~cwd =
  match t_opt with
  | None -> No_factory
  | Some t -> resolve t ~cwd

let cleanup (t : t) =
  let runtimes =
    Eio.Cancel.protect (fun () ->
      with_lock t (fun () ->
        let acc = Hashtbl.fold (fun _ r acc -> r :: acc) t.cache [] in
        Hashtbl.reset t.cache;
        acc))
  in
  let first_err = ref None in
  List.iter
    (fun r ->
      try Keeper_turn_sandbox_runtime.cleanup r with
      | Eio.Cancel.Cancelled _ as exn ->
        let bt = Printexc.get_raw_backtrace () in
        (match !first_err with
         | Some (Eio.Cancel.Cancelled _, _) -> ()
         | Some _ | None -> first_err := Some (exn, bt))
      | exn ->
        let bt = Printexc.get_raw_backtrace () in
        if Option.is_none !first_err then first_err := Some (exn, bt))
    runtimes;
  match !first_err with
  | None -> ()
  | Some (exn, bt) -> Printexc.raise_with_backtrace exn bt

let create_for_switch ~sw ~config ~meta =
  let t = create ~config ~meta () in
  Eio.Switch.on_release sw (fun () -> cleanup t);
  t
