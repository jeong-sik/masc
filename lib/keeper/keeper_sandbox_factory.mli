(** Turn-scoped factory for {!Keeper_turn_sandbox_runtime.t}.

    A single keeper turn may dispatch tool calls from different cwds,
    each implying a different [in_playground] state.  The factory
    centralizes the {!Keeper_sandbox_runner.effective_sandbox_profile}
    invariant, evaluates [in_playground] from the call-site [cwd] only for
    runtime workspace reuse, and memoizes one runtime per
    [(in_playground, network_mode)]
    so a guest runtime is created at most once per compatible dispatch
    context within a turn.  The runtime can still execute from different cwd
    values inside its playground; each is projected to its container path.

    Background: pre-PR-3b, [keeper_tools_agent_core.make_tool_bundle] inspected
    [meta.sandbox_profile] eagerly at turn-start.  The factory still creates
    runtimes lazily at each call site, but freezes its construction meta so
    path resolution and dispatch use one sandbox profile for the whole turn.
    Registry reconciliation takes effect on the next turn; consulting it
    mid-turn can otherwise route a cwd scoped to one backend through another.
    The declared sandbox profile remains the execution contract. *)

type guest_profile =
  | Docker_guest
  | Micro_vm_guest

type runtime_binding = private
  { runtime : Keeper_turn_sandbox_runtime.t
  ; guest_profile : guest_profile
  ; network_mode : Keeper_types_profile_sandbox.network_mode
  ; microvm_backend : Keeper_microvm_backend.t option
        (** The backend a microVM guest boots on: the declaration of the meta
            the runtime was created from. [None] for a Docker guest, and for
            a microVM meta that declares none, whose start then fails. *)
  ; image : (string, Keeper_sandbox_image_resolver.error) result
        (** The turn's [sandbox_image] resolved through the host catalog.
            [Error] still binds the runtime: a caller that only needs the
            guest's host root works, and starting the guest fails with the
            catalog's reason. *)
  }
      (** The immutable execution contract frozen with the runtime. Consumers
          use these fields instead of pairing the runtime with another meta
          snapshot. *)
type resolve_result =
  | Runtime of runtime_binding
  | No_factory
  | Remote_ssh_profile
      (** The effective profile is [Remote_ssh]. A constructor of its own so
          no guest consumer reads it as a runtime it can use: they
          fail closed on it, and SSH dispatch has its own path. *)

type t

val create :
  ?default_network_override:Keeper_types_profile_sandbox.network_mode ->
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  unit ->
  t
(** Create an empty factory.  [default_network_override], when supplied,
    is applied to every runtime created via {!resolve}. The caller owes it a
    {!cleanup}: a runtime that was not cleaned up holds its Docker container
    until the server stops, and [Keeper_superseded_docker_containers] never
    removes a container that is held. *)

val create_for_switch :
  sw:Eio.Switch.t ->
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  t
(** {!create}, with the {!cleanup} owed to [sw]: it runs when [sw] ends,
    whether the work returned, raised or was cancelled. An earlier {!cleanup}
    is allowed. *)

val execution_profile :
  t -> Keeper_types_profile_sandbox.sandbox_profile * Keeper_types_profile_sandbox.network_mode
(** The profile and selected network used by {!resolve}, including an override.
    Read the frozen turn choice without resolving an image, locking or
    creating a runtime. SSH runs on the endpoint's own network. *)

val resolve :
  t ->
  cwd:string ->
  resolve_result
(** Returns [Runtime binding] when {!Keeper_sandbox_runner.effective_sandbox_profile}
    yields a guest profile for the construction meta. [in_playground] is
    derived from [cwd] vs the keeper's playground root for runtime workspace
    reuse only. Memoizes per [(in_playground, network_mode, host_root)] so
    subsequent compatible calls reuse the same guest without crossing
    sandbox-profile drift. The first guest request captures the resolved
    image and the Docker resource settings for the factory's life. A later
    request with a different working directory or a retry uses the same
    launch settings. A new turn sees updates.

    [Remote_ssh_profile] is returned when the effective profile is
    [Remote_ssh] (there is no guest runtime to resolve for it; consumers fail
    closed). [No_factory] is only produced by {!resolve_opt}. *)

val resolve_opt :
  t option ->
  cwd:string ->
  resolve_result
(** [No_factory] when [t option] is [None]. Otherwise delegates to {!resolve}.
    Lets call sites distinguish "factory missing" from [Remote_ssh_profile]. *)

val cleanup : t -> unit
(** Tears down every runtime created via {!resolve}.  Idempotent. *)
