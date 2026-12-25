(** Sandbox target helpers for typed Shell IR dispatch. *)

type target_error =
  { message : string
  ; fields : (string * Yojson.Safe.t) list
  ; class_ : Tool_result.tool_failure_class
  }

(** Where a request can be run boxed before the judge is asked.
    [Boxed] carries a target whose runner asks the endpoint's shim for the
    observe box; [No_box] says why there is none, in the operator's words —
    an endpoint may have no shim, a shim may advertise no box, the endpoint
    may not be reachable. Resolved lazily: the microvm Observe route acquires
    the guest, which may boot it, only when the gate has declined every
    cheaper authority and would otherwise pay the judge. Guest_local is
    refused before the route acquires a guest. *)
type observe_route =
  | Boxed of
      { target : Masc_exec.Sandbox_target.t
      ; run : Keeper_types_profile_sandbox.observation_run
      }
  | No_box of string

val protocol_mode_of_run :
  Keeper_types_profile_sandbox.observation_run -> Exec_ssh_protocol.mode
(** The box the keeper TOML names, in the words the shim's request takes:
    [Observe] asks for the shim's observe box, [Guest_local] for the one that
    lets writes land inside the guest. *)

val observe_route_for_endpoint :
  ?capture_dir:string ->
  ?on_receipt:(Keeper_sandbox_remote.execution_observation -> unit) ->
  run:Keeper_types_profile_sandbox.observation_run ->
  timeout_sec:float ->
  target_of_runner:(Masc_exec.Sandbox_target.runner -> Masc_exec.Sandbox_target.t) ->
  Keeper_sandbox_remote.t ->
  observe_route
(** Resolve actual shim capability on a provisioned endpoint. Docker accepts
    Observe only because its host mounts can write through. MicroVM rejects
    Guest_local while volume ownership is unverified. OpenSSH Observe and
    Guest_local both require the endpoint's [private_home] declaration: the
    Observe box reads the whole account and returns what it reads, so on a
    shared account the request keeps the judge. A refusal is [No_box] and does
    not itself establish isolation of the underlying workspace.

    [capture_dir] is {!Keeper_sandbox_remote.runner}'s. *)

type guest_dispatch =
  { target : Masc_exec.Sandbox_target.t
  ; runtime : Keeper_turn_sandbox_runtime.t
  ; sandbox_profile : Keeper_types_profile_sandbox.sandbox_profile
  ; network_mode : Keeper_types_profile_sandbox.network_mode
  ; microvm_backend : Keeper_microvm_backend.t option
      (** {!Keeper_sandbox_factory.runtime_binding.microvm_backend}: the
          backend the guest boots on, not the caller's meta snapshot. *)
  ; observe_route : unit -> observe_route
  }

type ssh_dispatch =
  { target : Masc_exec.Sandbox_target.t
  ; observe_route : unit -> observe_route
  }

val target_error
  :  ?fields:(string * Yojson.Safe.t) list
  -> class_:Tool_result.tool_failure_class
  -> string
  -> target_error

val profile_contract_mismatch
  :  expected:Keeper_types_profile_sandbox.sandbox_profile
  -> actual:Keeper_types_profile_sandbox.sandbox_profile
  -> target_error
(** A typed pre-effect rejection for a caller meta that disagrees with the
    turn factory. *)

val command_folder
  :  base_path:string
  -> keeper_name:string
  -> target:Masc_exec.Sandbox_target.t
  -> string
  -> (string, Keeper_remote_path.jail_refusal) result
(** The name that [cwd], a folder as this host names it, has on the machine
    [target] runs commands on: below the target's own [workspace_root] on an
    SSH endpoint and in a microVM guest, and unchanged for every other target.

    The path check reads a relative path from the command's folder and compares
    it with the roots of that machine. Given this host's name instead, it read
    ["../x"] from a checkout as a path of this host, which no root of the
    endpoint holds, and refused the Keeper its own folder. *)

(** Build the Shell IR target from the factory's immutable runtime binding.
    A Docker guest runs stages by [docker exec] into its mounted tree; a
    microvm guest runs them over the remote lane into the tree on its work
    volume, with no pipeline runner. The volume name alone does
    not establish exclusive workspace ownership. Neither starts its
    container here: the first stage does, and each runtime owns its
    creation-time image check. A caller meta that disagrees with the factory
    fails before dispatch.

    With [capture_dir], a stage's result carries both streams as files below it,
    from either kind of guest and from the observe route. *)
val guest_target
  :  binding:Keeper_sandbox_factory.runtime_binding
  -> meta:Keeper_meta_contract.keeper_meta
  -> cwd:string
  -> timeout_sec:float
  -> base_path:string
  -> ?capture_dir:string
  -> ?on_receipt:(Keeper_sandbox_remote.execution_observation -> unit)
  -> unit
  -> (guest_dispatch, target_error) result

val ssh_target
  :  endpoint:Exec_ssh_endpoint.t
  -> base_path:string
  -> meta:Keeper_meta_contract.keeper_meta
  -> timeout_sec:float
  -> ?ssh_bin:string
  -> ?capture_dir:string
  -> ?on_receipt:(Keeper_sandbox_remote.execution_observation -> unit)
  -> ?access:Keeper_sandbox_remote.access
  -> unit
  -> (ssh_dispatch, target_error) result
(** Resolve the keeper's endpoint and construct a fail-closed SSH target.
    Pipeline dispatch remains unsupported until a native remote pipeline
    contract exists.

    [access] picks the preflight the target must pass; it defaults to
    [Read_write], the whole preflight. [Read_only] leaves out the free-disk
    floor.

    Before the preflight it reads the Keeper's secret env the endpoint lists
    ({!Keeper_sandbox_ssh.secret_env_for_keeper}) and gives it to every
    command the target and its observe route run
    ({!Keeper_sandbox_ssh.with_secret_env}). A store that cannot be read
    refuses the target with [remote_ssh_secret_env_unreadable].

    [capture_dir] is {!guest_target}'s. *)
