(** The remote lane's endpoint for a keeper, by profile. *)

(** Why a Keeper's tree cannot be used through the lane now. *)
type unavailable =
  | Unanswered of string
      (** The SSH machine did not answer its readiness check
          ({!Keeper_sandbox_remote.Preflight_unanswered}). The same call can
          succeed once it does. *)
  | Refused of string
      (** Any other reason: the declaration, what the machine answered, a
          guest or a snapshot that is not there. The text does not say
          whether time changes it. *)

val unavailable_text : unavailable -> string

val refused : ('a, string) result -> ('a, unavailable) result
(** A step whose error is text, as {!Refused}. *)

type read_authority
(** One attached endpoint and its declared path authority, captured together.
    It starts no guest and cannot select a replacement endpoint on dispatch. *)

val capture_read_authority :
  config:Workspace.config -> meta:Keeper_meta_contract.keeper_meta -> unit ->
  (read_authority option, unavailable) result
(** [None] for a shared Docker tree. SSH captures the actual typed declaration.
    Apple captures a route and host snapshot without observing the guest;
    guest use must go through {!with_read_authority_endpoint}. Other MicroVMs
    capture the attached endpoint without booting it. *)

val ssh_endpoint :
  ?purpose:Keeper_sandbox_remote.dispatch_purpose ->
  access:Keeper_sandbox_remote.access ->
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  Exec_ssh_endpoint.t ->
  (Keeper_sandbox_remote.t, unavailable) result
(** One SSH declaration as an endpoint for this Keeper, created and (when
    preflight is enabled) checked for [access]: the Keeper's own, or the one
    a call named. The declaration is taken as given, so the caller has
    already decided the Keeper may run there
    ({!Keeper_sandbox_ssh.resolve_call_endpoint}). As with {!endpoint},
    [purpose] only controls how a fresh preflight is reported. *)

val ssh_read_authority :
  config:Workspace.config -> meta:Keeper_meta_contract.keeper_meta -> Exec_ssh_endpoint.t ->
  (read_authority, unavailable) result
(** The read authority of a [remote_ssh] Keeper on one SSH declaration:
    {!ssh_endpoint} for [Read_only], kept with the declaration it came from. *)

val with_read_authority_endpoint :
  ?timeout_sec:float -> read_authority -> config:Workspace.config -> meta:Keeper_meta_contract.keeper_meta ->
  (Keeper_sandbox_remote.t -> ('a, string) result) -> ('a, string) result
(** Use the captured endpoint within the callback. Check the owning
    workspace, Keeper, profile and captured microVM backend/network. Apple
    additionally checks observed ownership labels, the host-side credential
    snapshot revision and the route under the process-local Keeper lifecycle
    owner, then releases that owner before the callback. Firecracker compares
    the attached guest's boot-specific vsock path, owner and environment with
    the captured route before using it. A captured microVM
    also reconciles the host shim config before dispatch; this neither selects
    another endpoint nor proves that the guest can read its mount. The Apple
    check does not prove the observed guest's mounted inode. The timeout bounds the guest inspection,
    not the entire call. SSH keeps the captured endpoint without reading
    current configuration. Any process may replace a guest between inspection
    and use. *)

val read_authority_identity : read_authority -> Yojson.Safe.t
(** The existing durable projection. It does not bind the Apple host snapshot
    revision; a reconstructed authority may have the same identity after that
    revision changes. *)
val read_authority_route : read_authority -> Yojson.Safe.t
(** Configuration route of this same captured endpoint, in the Task review's
    route vocabulary. The host compares current configuration with this value;
    it must not recapture a different route after acquiring the endpoint. *)
val apple_snapshot_route :
  config:Workspace.config -> meta:Keeper_meta_contract.keeper_meta -> (Yojson.Safe.t, string) result
(** Observe the host snapshot and route without observing or executing the guest. *)
val microvm_endpoint_route : Keeper_sandbox_remote.t -> Yojson.Safe.t
(** A microVM endpoint in the Task review's route vocabulary: what carries its
    requests (an exec argv, or a guest agent's socket and owner) and its
    workspace root. *)
val read_authority_workspace_root : read_authority -> string

val in_shared_tmp : string -> bool
(** Whether this endpoint path is /tmp or lies in it, by its spelling. Every
    keeper of the endpoint and every account on that machine can leave a file
    or a link there. *)

val names_shared_tmp :
  Keeper_types_profile_sandbox.sandbox_profile -> path:string -> cwd:string option -> bool
(** Whether a file tool of a keeper on this profile names a path in /tmp of an
    SSH endpoint, by the spelling {!declared_lookup_of_endpoint} reads. Whether
    that endpoint declares /tmp in [allowed_paths] is not asked here, so any
    endpoint that opens /tmp gets the provenance rule and where [remote_root]
    lies in /tmp the absolute name of the keeper's own file counts too. A link
    is not followed. A Docker or Micro_vm keeper's file tools open no /tmp of
    the sandbox. *)

(** Where a path the keeper's tree refused stands against the endpoint's
    declared roots ([allowed_paths]). *)
type declared_lookup =
  | Not_an_endpoint_spelling
      (** A relative [path] with no [cwd] or a relative one names the
          keeper's tree; and a Docker or Micro_vm keeper's endpoint declares
          no roots. Nothing was looked up. *)
  | Declared_path of string
      (** The endpoint path, lexically normalized, to read as itself. *)
  | Outside_declared_roots of { declared_roots : string list }
      (** An absolute spelling under none of the endpoint's declared roots,
          which are listed as declared, possibly none. *)

val read_authority_declared_match :
  read_authority -> string -> Exec_policy_paths.extra_root_match option
(** The authority's declared root that admits the path, with the path
    lexically normalized. [None] when no declaration was captured. *)
val read_authority_declared_lookup_of_args :
  read_authority -> path:string -> cwd:string option -> declared_lookup
(** {!declared_lookup_of_endpoint} on the declaration the authority captured;
    [Not_an_endpoint_spelling] when it captured none. *)

val microvm_endpoint :
  ?timeout_sec:float ->
  Keeper_turn_sandbox_runtime.t ->
  (Keeper_sandbox_remote.t, string) result
(** The turn runtime's guest as an endpoint, started if it is not up.
    Boot prepares the image, shim, work volume and identity snapshot. The
    Execute target acquires its endpoint through this on each call, so the
    runtime can restart a guest that went away between calls. *)

val endpoint :
  ?purpose:Keeper_sandbox_remote.dispatch_purpose ->
  ?turn_sandbox_factory:Keeper_sandbox_factory.t ->
  ?access:Keeper_sandbox_remote.access ->
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  cwd:string ->
  unit ->
  (Keeper_sandbox_remote.t, string) result
(** Remote_ssh: the runtime.toml endpoint, created and (when preflight is
    enabled) checked. Micro_vm: the turn factory's running guest, started if
    it is not up; without a factory the call is refused
    ([microvm_remote_requires_turn_sandbox_factory]) because starting the
    guest belongs to the turn that owns it -- which a write to a stopped
    guest needs. A caller that only needs a guest already running takes
    {!attached_guest_endpoint}. Docker: refused
    ([docker_has_no_remote_lane]).

    [purpose] determines how an OpenSSH preflight is reported. It defaults
    to [Keeper_command] and never changes the checks or their verdict.
    [access] only matters to Remote_ssh, whose preflight leaves out the
    free-disk floor for [Read_only]. It defaults to [Read_write]: a caller
    that does not say it only reads gets the whole preflight. *)

val attached_guest_endpoint :
  ?purpose:Keeper_sandbox_remote.dispatch_purpose ->
  ?timeout_sec:float ->
  ?access:Keeper_sandbox_remote.access ->
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  unit ->
  (Keeper_sandbox_remote.t, string) result
(** The endpoint for a caller that owns no turn. Micro_vm: the guest named by
    the keeper and the base path, reached without starting it -- so a read
    from outside the keeper cannot spend a VM boot or write the identity
    snapshot and work root that a boot creates. Remote_ssh: the same endpoint
    {!endpoint} returns, since finding it never needed a turn. Docker:
    refused, as there is no endpoint to reach.

    Use {!endpoint} from inside a turn: a turn owns the guest's lifecycle and
    is entitled to start it, which a write to a stopped guest requires. *)

val endpoint_root :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  (string, string) result
(** The endpoint-wide root, without reaching the endpoint: the registry
    entry's [remote_root] for Remote_ssh, the work volume's guest mount for
    Micro_vm. *)

val workspace_root :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  (string, string) result
(** The resolved workspace used for path translation:
    [<endpoint_root>/<sanitized keeper name>]. *)

val path_lane :
  Keeper_meta_contract.keeper_meta ->
  (Keeper_remote_path.lane, string) result
(** The lane whose words a refused Keeper path is named in. A Docker keeper
    has no remote lane and gets the same refusal as {!endpoint_root}. *)

val declared_match_of_endpoint :
  Exec_ssh_endpoint.t -> string -> Exec_policy_paths.extra_root_match option
(** Validate the path lexically and keep the declared root that admitted it.
    A backend read checks its opened file against that same root. *)

val declared_endpoint_match :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  string ->
  (Exec_policy_paths.extra_root_match option, string) result
(** [Ok (Some m)] when an OpenSSH keeper names an absolute path that lies
    under one of its endpoint's declared roots ([allowed_paths],
    {!Exec_policy_paths.extra_root_path}): [m.path] is the endpoint path,
    lexically normalized, and [m.root] the declared root that admitted it. A
    reader that opens the path on the endpoint checks the opened file
    against that root (#35934). [Ok None] for a relative path, a path under
    no declared root, and every Docker or Micro_vm keeper (neither declares
    roots). [Error] when the keeper's endpoint cannot be resolved.

    It does not look at the keeper's own host bookkeeping tree. Ask it only
    for a path that tree refused: a name the tree accepts must keep meaning
    the keeper's own file, whatever a declared root's spelling covers. *)

val declared_lookup_of_endpoint :
  Exec_ssh_endpoint.t -> path:string -> cwd:string option -> declared_lookup
(** What a file tool's [path] and [cwd] name together on this endpoint: an
    absolute [path] as itself, a relative [path] under an absolute [cwd]
    joined to it. *)

val declared_endpoint_lookup_of_args :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  path:string ->
  cwd:string option ->
  (declared_lookup, string) result
(** {!declared_lookup_of_endpoint} on the keeper's own endpoint. The endpoint
    is resolved only for an OpenSSH keeper's absolute spelling; [Error] when
    it cannot be. *)

val is_guest_booted :
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  unit ->
  bool
(** Pure in-memory query: whether the remote endpoint is booted/ready in this process.
    True for Remote_ssh, false for Docker, and reflects the booted state for Micro_vm. *)

val replace_guest_of_another_build :
  timeout_sec:float ->
  config:Workspace.config ->
  meta:Keeper_meta_contract.keeper_meta ->
  (unit, string) result
(** Called before a person reads a Keeper's files, where no turn is there to do
    it: {!Keeper_turn_sandbox_runtime.replace_guest_of_another_build} for the
    Keeper's guest, unless this process already booted or adopted that guest. *)
