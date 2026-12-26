(** [keeper_lane_status]: the execution lane's own account of
    itself. A projection of {!Keeper_sandbox_remote.report}, which is what
    this process learned from its own probes and dispatches to the keeper's
    endpoint. Reads endpoint declarations, dispatches nothing, stores nothing
    on disk;
    empty after a server restart, and says so. *)

val json_of_report : Keeper_sandbox_remote.lane_report -> Yojson.Safe.t
(** [lane], [endpoint], [probe] ({["state"]} not_asked | answered | failed),
    [last_dispatch] (null, or {["outcome"]} payload_finished | lane_failed
    with the failure class and the detail the keeper saw), and
    [operator_action]: guidance from the latest probe or dispatch observation.
    An answered probe also reports a kernel boot comparison scoped to this
    process and endpoint declaration, with workspace continuity unknown.
    A failed probe's guidance is dated by its [at_unix] and names a later
    Execute on that endpoint as what asks it again; this read does not.
    Execute never reads this observation; an OpenSSH Execute reuses only what
    the endpoint refused in its own Keeper's preflight, for
    [ssh_preflight_ttl_sec]. A matching reported
    release needs no action; an unequal reported release and an unreported
    release have distinct guidance. An unreported release means provenance
    cannot be compared, not that a mismatch was established. A local timeout
    does not establish whether the payload started or what effects occurred;
    a remote timeout is the shim's report of its own payload timeout. *)

val own_lane :
  config:Workspace.config -> meta:Keeper_meta_contract.keeper_meta -> Yojson.Safe.t
(** The Keeper's own lane and nothing else: what {!handle} answers without
    the [endpoints] list. A view of every Keeper's own lane reads this, so
    its rows do not each carry the whole registry. *)

val handle :
  config:Workspace.config
  -> meta:Keeper_meta_contract.keeper_meta
  -> args:Yojson.Safe.t
  -> Yojson.Safe.t
(** The tool: {!own_lane}, and for a remote_ssh keeper [endpoints] as well.
    [endpoints] lists the keeper's own endpoint and every registered endpoint
    one of its calls may name ({!Keeper_sandbox_ssh.endpoints_for_keeper}).
    Each item has [name], [home], the operator's [note] or null, and the
    fields of {!json_of_report} for this keeper on that endpoint; an endpoint
    not dispatched to in this process reads [not_asked]. When the list cannot
    be read, [endpoints] is null and [endpoints_unavailable] says why.

    A docker keeper hears that it has no remote lane. A remote_ssh
    keeper whose endpoint cannot be named from its declarations hears that as
    [unreachable] with the operator action. A microvm keeper whose guest
    cannot be attached hears [unreachable]: when the runtime observes the
    guest as not running, with a [note] that the next Execute tries to start
    it and no operator action; otherwise with an operator action. Otherwise
    {!json_of_report} of the endpoint's report, with the keeper's [profile]
    added. *)
