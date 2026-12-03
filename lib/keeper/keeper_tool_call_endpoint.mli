(** The endpoint one tool call runs on.

    A Keeper keeps its own sandbox, and a call may name another registered
    SSH endpoint with its [endpoint] argument. Each tool that takes the
    argument asks here, once per call, and carries the answer to path
    resolution, the Gate and dispatch. *)

type refusal =
  { class_ : Tool_result.tool_failure_class
        (** [Policy_rejection] for what the caller wrote, and
            [Dependency_unavailable] for configuration or an endpoint the
            caller did not choose. *)
  ; detail : string
  }

val requested : Yojson.Safe.t -> (string option, string) result
(** The call's [endpoint] argument: a trimmed name, or nothing. A blank name
    is an error, since reading it as the Keeper's own endpoint would run the
    call somewhere the caller did not say. *)

val resolve :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  requested:string option ->
  (Exec_ssh_endpoint.t option, refusal) result
(** The declaration the call runs on. A [remote_ssh] Keeper always gets one:
    its own endpoint when the call named nothing, the named one otherwise, as
    {!Keeper_sandbox_ssh.resolve_call_endpoint} decides. A Docker or microVM
    Keeper has no SSH endpoint and gets [None]; a name from one is refused.
    Reads the Keeper's manifest and runtime.toml, and contacts nothing. *)

val read_authority :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  args:Yojson.Safe.t ->
  Keeper_sandbox_remote_lane.read_authority option ->
  (Keeper_sandbox_remote_lane.read_authority option, refusal) result
(** The read authority of one Read or Grep call. With no captured authority
    the call's own [endpoint] argument decides, through {!resolve}; [None] is
    a shared Docker tree or a microVM whose endpoint the read backend finds.
    A caller that already captured an authority keeps it, and a call that
    names an endpoint on top of one is refused: the captured endpoint is the
    only one that read may reach. *)
