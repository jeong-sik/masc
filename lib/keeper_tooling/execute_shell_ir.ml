module Shell_gate = Masc_exec_command_gate.Shell_command_gate

let lit text = Masc_exec.Shell_ir.Lit (text, Masc_exec.Shell_ir.default_meta)

let simple_bin
      ?cwd_raw
      ?(sandbox = Masc_exec.Sandbox_target.host ())
      bin
      args
  =
  let cwd =
    match cwd_raw with
    | None -> None
    | Some raw -> Some (Masc_exec.Path_scope.of_raw raw)
  in
  Masc_exec.Shell_ir.Simple
    { bin
    ; args = List.map lit args
    ; env = []
    ; cwd
    ; redirects = []
    ; sandbox
    }
;;

type dispatch_error =
  | Gate_reject of string
  | Cannot_parse of Shell_gate.parse_reason
  | Too_complex of Shell_gate.too_complex_reason
  | Path_reject of string

let parse_reason_tag = Shell_gate.parse_reason_tag
let too_complex_reason_tag = Shell_gate.too_complex_reason_tag

let requires_existing_dir_of_sandbox = function
  | Masc_exec.Sandbox_target.Host
  | Docker _ -> true
  | Micro_vm _ | Ssh _ | Delegated _ -> false
;;

(* An ssh or microVM command runs in the Keeper's own root on the endpoint
   or in the guest, and Execute reports its cwd under that root; an ssh
   endpoint may also declare extra roots ([exec.ssh.endpoints.<name>]
   allowed_paths). Every other target keeps the default workdir + /tmp
   boundary. *)
let extra_roots_of_sandbox = function
  | Masc_exec.Sandbox_target.Host
  | Docker _
  | Delegated _ -> []
  | Micro_vm { workspace_root; _ } -> [ workspace_root ]
  | Ssh { endpoint; _ } -> endpoint.workspace_root :: endpoint.allowed_paths
;;

let validate_paths
      ?requires_existing_dir
      ?sandbox
      ?(host_extra_roots = [])
      ?(host_mount_aliases = [])
      ~workdir
      ir
  =
  let requires_existing_dir =
    match requires_existing_dir, sandbox with
    | Some req, _ -> req
    | None, Some target -> requires_existing_dir_of_sandbox target
    | None, None -> true
  in
  let extra_roots =
    match sandbox with
    | Some target -> extra_roots_of_sandbox target
    | None -> []
  in
  Exec_policy.validate_shell_ir_paths
    ~requires_existing_dir
    ~workdir
    ~host_extra_roots
    ~host_mount_aliases
    ~extra_roots
    ir
;;

let admit ~allow_pipes ~host_extra_roots ~host_mount_aliases ~workdir ~sandbox ir =
  let gate_verdict =
    Shell_gate.gate_typed
      ~ir
      ~syntax_policy:{ allow_pipes; redirect_allowed = true }
      ~sandbox:{ target = sandbox }
      ()
  in
  match gate_verdict with
  | Shell_gate.Reject { diagnostic; _ } -> Error (Gate_reject diagnostic)
  | Shell_gate.Cannot_parse { reason } -> Error (Cannot_parse reason)
  | Shell_gate.Too_complex { reason } -> Error (Too_complex reason)
  | Shell_gate.Allow _context ->
    (match
       validate_paths
         ~sandbox
         ~host_extra_roots
         ~host_mount_aliases
         ~workdir
         ir
     with
     | Error error -> Error (Path_reject error)
     | Ok () -> Ok ())
;;

(* The gate and the path check stat and realpath the command's paths, one
   ancestor at a time for a path that does not exist. On the caller's fiber
   each call held the caller's whole domain until the kernel answered; Keeper
   turns call from the main domain, so HTTP waited behind it (#46410). Neither
   performs an Eio effect, so both run on a host system thread. The command
   itself still runs on the caller's fiber. *)
let dispatch
      ?(allow_pipes = true)
      ?(host_extra_roots = [])
      ?(host_mount_aliases = [])
      ~workdir
      ~sandbox
      ?base_host_env
      ?timeout_sec
      ?stdin_content
      ?on_output_chunk
      ir
  =
  match
    Systhread_host.run ~label:"execute-shell-admission" (fun () ->
      admit ~allow_pipes ~host_extra_roots ~host_mount_aliases ~workdir ~sandbox ir)
  with
  | Error _ as error -> error
  | Ok () ->
    Ok
      (Masc_exec.Exec_dispatch.dispatch
         ?base_host_env
         ?timeout_sec
         ?stdin_content
         ?on_output_chunk
         ir)
;;
