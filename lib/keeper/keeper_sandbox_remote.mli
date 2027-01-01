(** Framed exec-shim runner for OpenSSH, MicroVM and Docker Observe.
    All transports use the same protocol and actual child receipts. *)

type openssh =
  { endpoint : Exec_ssh_endpoint.t
  ; workspace_keeper : Keeper_id.Keeper_name.t option
    (** Bound by [of_openssh] for a pool. Separate owners never share an
        SSH master, probe, or workspace preflight. *)
  ; ssh_bin : string
  ; identity_file : string  (** Resolved against the workspace base path. *)
  ; known_hosts_file : string  (** Resolved against the workspace base path. *)
  }

type container_exec =
  { prefix : string list
    (** The whole exec argv up to and including the guest name, built by the
        declaring runtime ({!Keeper_sandbox_microvm.shim_exec_prefix_for}).
        It is prebuilt rather than assembled here because the three runtimes
        disagree on more than the executable -- the stdin flag, whether a
        separator precedes the command, and how the identity the shim
        runs as is mapped. *)
  ; probe_prefix : string list option
    (** The exec argv without stdin-streaming flags for probe executions.
        When [None], falls back to [prefix]. *)
  ; container_name : string  (** The running guest. *)
  ; shim_path : string  (** Absolute guest path of [masc-exec-shim]. *)
  }

type agent_socket =
  { host_socket : string  (** Unix socket on the host. *)
  ; expected : Keeper_guest_socket.expected  (** Required owner in the hello. *)
  ; connection : Keeper_guest_socket.connection  (** Protocol before the hello. *)
  }

(** How a request reaches a microVM guest's shim. *)
type microvm_delivery =
  | Exec_per_request of
      { prefix : string list
        (** the exec argv up to and including the guest name, as
            {!Keeper_sandbox_microvm.shim_exec_prefix_for} built it *)
      ; probe_prefix : string list option
        (** the same without stdin-streaming flags, for probes; [None] uses
            [prefix] *)
      }  (** one exec of the shim per request *)
  | Agent_socket of agent_socket  (** One connection per request to the guest agent. *)

type microvm =
  { container_name : string  (** the running guest *)
  ; shim_path : string  (** absolute guest path of [masc-exec-shim] *)
  ; delivery : microvm_delivery
  }

type transport =
  | Openssh of openssh
  | Microvm of microvm
  | Docker_exec of container_exec

type t

val of_openssh : base_path:string -> keeper_name:string -> openssh -> t
(** Endpoint name, remote root, env allowlist, connect timeout and session
    ceiling come from the registry entry; the keeper's GitHub identity is
    [<remote_root>/<keeper>/.config/gh], as the bootstrap installs it. *)

val of_container_exec :
  base_path:string ->
  keeper_name:string ->
  remote_root:string ->
  gh_config_dir:string ->
  injected_env:(string * string) list ->
  env_allowlist:string list ->
  connect_timeout_sec:int ->
  max_concurrent_sessions:int ->
  container_exec ->
  t
(** A guest endpoint. [remote_root] is the guest path of the work volume and
    [gh_config_dir] the guest path of the mounted GitHub identity snapshot.
    [injected_env] is server-authored env (the guest's identity settings) sent
    with every request beyond [GH_CONFIG_DIR], [GIT_TERMINAL_PROMPT] and the
    Keeper's commit names ({!Exec_ssh_protocol.keeper_git_author_env});
    the guest's shim must allowlist those names in its config for them to
    reach the payload. *)

val of_agent_socket :
  base_path:string ->
  keeper_name:string ->
  remote_root:string ->
  gh_config_dir:string ->
  injected_env:(string * string) list ->
  env_allowlist:string list ->
  connect_timeout_sec:int ->
  max_concurrent_sessions:int ->
  container_name:string ->
  shim_path:string ->
  host_socket:string ->
  expected:Keeper_guest_socket.expected ->
  t
(** The same guest endpoint as {!of_container_exec}, reached through the
    guest agent's published socket instead of an exec per request.
    [connect_timeout_sec] bounds how long a request waits for the agent's
    hello; an agent whose hello {!Keeper_guest_socket.refusal} refuses gets no
    request. *)

val of_firecracker_socket :
  base_path:string ->
  keeper_name:string ->
  remote_root:string ->
  gh_config_dir:string ->
  injected_env:(string * string) list ->
  env_allowlist:string list ->
  connect_timeout_sec:int ->
  max_concurrent_sessions:int ->
  container_name:string ->
  shim_path:string ->
  host_socket:string ->
  expected:Keeper_guest_socket.expected ->
  t
(** Connect to the vsock device's Unix socket for this Firecracker boot.
    The port negotiation precedes every probe, request and interactive
    session. The same owner and source checks apply as in {!of_agent_socket}. *)

val forget_firecracker_guest : base_path:string -> container_name:string -> unit
(** Release per-boot session and probe state under the Keeper lifecycle
    owner after confirmed removal or replacement, before lending a new
    endpoint. In-flight users retain their own references. *)

val of_docker_exec :
  base_path:string ->
  keeper_name:string ->
  remote_root:string ->
  gh_config_dir:string ->
  injected_env:(string * string) list ->
  env_allowlist:string list ->
  connect_timeout_sec:int ->
  max_concurrent_sessions:int ->
  container_exec ->
  t
(** Docker's framed Observe transport. The runtime supplies the actual
    running container, shim path and exec argv. Payload cwd/argv already use
    guest paths. Only [Observe] is accepted: a Docker guest may mount host
    files read-write, so neither [Guest_local] nor [Effect] is observational.
    This constructor does not provision a shim or start a container. *)

val name : t -> string
(** Endpoint name for logs and error codes: the registry key for OpenSSH,
    the container name for a guest. *)

val same_endpoint : t -> t -> bool
(** Same resolved transport, policy, workspace, Keeper and login location.
    Does not compare or read credentials held by the remote host. *)

val workspace_root : t -> string
(** The exact request jail/default cwd used by ordinary payloads. *)

val keeper_root : remote_root:string -> keeper_name:string -> string
val openssh_keeper_root : Exec_ssh_endpoint.t -> keeper_name:string -> string
(** Pure per-Keeper endpoint root shared by namespace resolution and transport. *)

val keeper_control_root : t -> string
(** OpenSSH [<endpoint_root>/<sanitized keeper name>], currently both its
    workspace and Keeper-scoped GitHub control root. The separate name
    prevents callers from inferring either role from the endpoint root. *)

val gh_config_dir : t -> string
(** Where this endpoint's [gh] keeps the Keeper's identity, and the value the
    lane injects as [GH_CONFIG_DIR] on every request:
    [<keeper_control_root>/.config/gh] for OpenSSH, the mounted snapshot path
    for a guest. *)

val empty_logout_mapping : t -> bool
(** True only when the endpoint confirms the whole GitHub hosts file is
    the empty mapping left by [gh auth logout]. No file bytes leave it. *)

val transport : t -> transport

(** Guest-local execution through this Keeper microVM runner is unavailable
    while named volumes cannot be verified as exclusive to the workspace. This reason is
    used both when selecting the observation route and when refusing a direct
    framed request. It does not establish isolation for other execution modes. *)
val microvm_guest_local_unavailable_reason : string

val injected_env : t -> (string * string) list
(** The server-authored env every request carries: [GH_CONFIG_DIR],
    [GIT_TERMINAL_PROMPT], [GIT_AUTHOR_NAME] and [GIT_COMMITTER_NAME] (both
    the Keeper's name), then the endpoint's own injected pairs. *)

val lane_prefix : transport -> string
(** ["remote_ssh"], ["microvm_remote"] or ["docker_observe"]: the prefix every lane-specific
    error code starts with. *)

(** What carries one request to the shim. *)
type carrier =
  | Local_process of
      { request : string list
        (** exact argv that delivers the framed request: the guest's
            prebuilt exec prefix with the guest path of the shim appended *)
      ; probe : string list  (** [request] with the shim asked for [--probe] *)
      }
  | Ssh_client of
      { openssh : openssh
        (** whose one connection carries the requests of {!runner} *)
      ; request : string list
        (** the pinned OpenSSH argv of a request that opens a connection of
            its own, as {!Stdio_request} does. It ends in one fixed remote
            command, which prints {!ready_line} and then becomes
            [masc-exec-shim]. The framed request is written only after that
            line was read *)
      }
  | Guest_agent of agent_socket
      (** an {!Agent_socket} guest: each request and probe is one connection
          to its agent, and no local process carries it *)

val carrier : t -> carrier

val create_ssh_connections :
  sw:Eio.Switch.t ->
  clock:float Eio.Time.clock_ty Eio.Resource.t ->
  cwd:Eio.Fs.dir_ty Eio.Path.t ->
  on_change:(Keeper_ssh_connection.change -> unit) ->
  openssh ->
  Keeper_ssh_connection.t
(** The connections to an OpenSSH endpoint that several commands share, with
    the options and the login of {!carrier}. An endpoint has its connect
    timeout and five seconds to answer. *)

val end_ssh_connections : (openssh -> bool) -> unit
(** End the connections of the OpenSSH endpoints that the function picks, with
    the commands on them, and forget what those endpoints' shims answered. It
    is asked about every declaration used since the server started, one that
    was edited since included. What a preflight found is kept until it is due:
    the next request opens a connection of its own, and that one's answer
    counts. Returns when the connections are gone. Call it on the domain of the
    server's root switch. *)

val sessions_on_one_connection : Exec_ssh_endpoint.t -> int
(** How many SSH sessions an endpoint has to take at once on a connection that
    carries everything sent to it: [max_concurrent_sessions] requests, the
    [--probe] of a preflight, which takes no slot and of which one runs at a
    time, and the connection's own. sshd refuses the ones above its
    [MaxSessions]. *)

val ready_line : string
(** The line an {!Ssh_client} request prints on stdout before the shim reads. *)

val request_not_ready :
  ?connection:Keeper_ssh_connection.ended ->
  waited_sec:float ->
  Keeper_ssh_connection.unready ->
  string
(** Why an {!Ssh_client} request was not sent, and why the connection it was
    to go over is over when it is. *)

(** What a call may leave on the endpoint's disk. *)
type access =
  | Read_only
      (** The call reads and leaves nothing: Read, Grep, a read authority, an
          Execute whose intent is [Auto]. *)
  | Read_write
      (** The call may write: Write, Edit, a checkout, an Execute that
          requests an effect, and an operator admitting a Keeper. *)

type dispatch_purpose =
  | Keeper_command
  | File_attribution
      (** The follow-up origin lookup for a file a tool already touched.
          The lookup and any preflight it initiates update lane standing
          without replacing the Keeper command in [last_dispatch]. *)

(** Why an endpoint did not pass its preflight. *)
type preflight_failure =
  | Preflight_refused of string
      (** The endpoint answered, and its answer is why. *)
  | Preflight_unanswered of string
      (** A step of the check got no answer: this server could not start
          [ssh], [ssh] itself failed, the connection was cut, or the time ran
          out. [ssh] ends with the same exit 255 whether nothing listened, the
          host key did not match or the login was refused, so all three are
          here. *)
  | Preflight_other_build of string
      (** The guest's agent answered, and it was built from another source than
          this server's ([Keeper_guest_socket.Other_source]): the guest
          outlived the server that booted it. Nothing was sent. The start a
          Keeper's command takes replaces the guest. *)

val preflight_failure_text : preflight_failure -> string

val preflight_failure_name : preflight_failure -> string
(** ["refused"], ["unanswered"] or ["other_build"]. *)

val with_workspace_dispatch : ?fresh:bool -> (unit -> 'a) -> 'a
(** Scope a Keeper tool invocation. When its pool readiness check needs a
    guest, keep the probe until the payload channel is ready or the tool
    leaves. Nested reads and stdio requests share this scope. [fresh:true]
    starts an independent one for a call that can outlive its parent.
    A health check outside this scope holds no guest for a command. *)

val check_preflight :
  ?purpose:dispatch_purpose ->
  ?force:bool -> ?access:access -> t -> (unit, preflight_failure) result
(** Verify endpoint reachability, shim major version, remote git/rg, the
    roots, and free disk. [force=true] refreshes the cached result. A
    [Read_only] call that the cached pass let through reuses it
    for [Env_config_sandbox.Preflight.ssh_read_ttl_sec]; what the endpoint
    refused, and what a [Read_write] call relies on, are reused for
    [Env_config_sandbox.Preflight.ssh_ttl_sec]. A check the endpoint did not
    answer is not reused: the callers already waiting for it share its result,
    and the next caller asks again.

    [access] defaults to [Read_write], which checks all of that. [Read_only]
    leaves out the free-disk floor and nothing else: a host under the floor
    still answers a read. A [Read_write] call keeps the floor even when its
    command deletes, because the preflight cannot tell a delete from a write.
    One pass fills the cache for both. With caching enabled, concurrent misses
    for the same endpoint, Keeper and environment share the refresh. A forced caller
    can reuse a pass only if its probe began after that caller requested
    the check. The probe of an OpenSSH endpoint whose connection is just being
    opened is the answer that opens it, also for a forced caller. *)

val check_admission_preflight : t -> (unit, string) result
(** Refresh the write preflight and verify the endpoint's provisioned GitHub
    login, if any. An endpoint with gh's empty post-logout mapping has no
    login to verify. An inconclusive probe cannot supply that evidence.
    The login verdict is uncached and applies only to admission. *)

val check_endpoint_preflight : t -> (unit, string) result
(** Uncached endpoint-root half of the OpenSSH preflight. GitHub login uses
    this before its one fixed Keeper-workspace bootstrap. A transport or shim
    refusal during the framed check remains a preflight-unavailable error;
    a missing-root error means the remote check actually executed and returned
    a nonzero status. Probe failures retain their probe diagnostics, and a shim
    without the Effect box is refused as [remote_ssh_effect_box_missing]. *)

val check_workspace_preflight : t -> (unit, string) result
(** Uncached Keeper-workspace structure check. It verifies only that the
    request root exists, so GitHub login is not blocked by payload tool or disk
    readiness. Transport or shim refusals remain preflight-unavailable errors,
    rather than claiming that the Keeper root is absent. Ordinary payloads use
    the full cached {!check_preflight}. *)

val invalidate_preflight : t -> unit
(** Forget this endpoint and Keeper's cached preflight after workspace
    bootstrap. A pass already in progress cannot repopulate the cache. *)

val observe_supported : t -> bool
(** Whether this endpoint's shim advertises the box: the
    [observe] capability in its [--probe] answer. Probes the endpoint once
    per process when nothing has asked yet, and remembers the answer with
    the endpoint's shared state. A probe that fails, or a shim that predates
    the box, is [false]; the caller then leaves the request with the judge. *)

(** {1 Lane report}

    What this process knows about the endpoint from its own probes and
    dispatches: a projection kept with the endpoint's shared state, never
    stored, empty after a restart. Each [dispatch_failure] is one return
    branch of {!runner}; the class is decided at the branch, not read out of
    the message. *)

type dispatch_failure =
  | Not_sent
      (** no byte of the request was written, so the command did not run: the
          endpoint did not answer its probe or was not ready for the request,
          or its shim does not offer the Effect box *)
  | Local_timeout  (** the host budget ran out before the shim answered *)
  | Remote_timeout  (** the shim's own timer killed the payload *)
  | Transport_failed
      (** the request was written and no readable trailer came back: the
          connection, the transport's exit, or a trailer this build cannot
          read; a version error names itself in the detail *)
  | Shim_refused
      (** the shim answered a [shim_error]: jail, config, box, or a run whose
          output did not all arrive *)
  | Trailer_disagreement  (** transport status and trailer contradict *)

type dispatch_record =
  | Payload_finished of
      { at : float
      ; status : Unix.process_status
      }
  | Dispatch_failed of
      { at : float
      ; failure : dispatch_failure
      ; detail : string
      }

type boot_change = Boot_unreported | Boot_first | Boot_unchanged | Boot_changed

type boot_observation =
  { boot_id : string option
  ; change : boot_change
  ; last_changed_at : float option
  }
(** Comparison with the last known boot UUID in this server process, for the
    same complete endpoint declaration. A change may be a reboot or endpoint
    replacement. Neither result proves workspace continuity. *)

type probe_report =
  | Probe_not_asked
  | Probe_answered of
      { major : Exec_ssh_protocol.major
      ; capabilities : string list
      ; release : string option
          (** The MASC release the shim was built from, as it named itself in
              the probe. [None] from a shim built before the field existed. *)
      ; source_identity : Source_identity.t option
          (** The source the shim was built from, as it named itself. A shim
              whose source is not {!Source_identity.current}, or that names
              none, is not this server's own; the server says so once
              ([remote_shim_outdated]) and keeps using it. *)
      ; observed_at : float
          (** Unix time this process got the probe's answer. The answer is
              kept for the life of the process, so it is the shim as of this
              moment and not necessarily the shim now. *)
      ; boot : boot_observation
      }
  | Probe_failed of
      { at : float
      ; detail : string
      }

type lane_report =
  { lane : string  (** {!lane_prefix} of the transport *)
  ; endpoint : string  (** {!name} *)
  ; probe : probe_report
  ; last_dispatch : dispatch_record option
  }

val outdated_shim_repair : t -> string
(** What an operator does when this endpoint's shim was not built from this
    server's source, as the [remote_shim_outdated] WARN says it. The shim is
    installed on the OpenSSH host or in this host's microVM shim directory.
    Firecracker copies it onto a read-only disk at boot. Container runtimes
    mount the host directory.
    For Docker the server knows only the path it execs in the container, and
    the sentence says no more than that. *)

val workspace_dispatch :
  keeper_name:string -> base_path:string -> openssh -> ticket:string ->
  Keeper_workspace_trace.receipt option
(** Read only an existing ticket on this Keeper's own pool channel. *)

val report_openssh : keeper_name:string -> base_path:string -> openssh -> lane_report
(** Read observations bound to this complete endpoint declaration and resolved
    transport configuration without creating a runner,
    cache entry, or remote probe. A changed host, root, credential path, policy
    or transport does not inherit the previous declaration's observations.
    The probe describes the shared endpoint. The last dispatch is the named
    Keeper's last command on the endpoint, or [None] before one in this
    process. A subsequent [File_attribution] lookup leaves it intact.
    File contents replaced at an unchanged credential path are not identified
    by this observation key. Every request nevertheless compares them with
    those its connection was opened with, and replaced ones open a new
    connection; cached observations never authorize one. *)

val openssh_probe : base_path:string -> assigned_keepers:string list -> openssh -> probe_report
(** The endpoint's cached probe. A Firecracker pool has one per Keeper, so
    report the most recent success or failure among current assignments.
    Reading it never opens a connection or wakes a VM. *)

val report : t -> lane_report
(** The endpoint's shared probe and this runner's Keeper-specific last dispatch. *)

(** What this server process last saw of one Keeper's lane. [Lane_failed]
    is a probe that gave no usable answer, a readiness check that got none, or
    a dispatch the endpoint did not deliver ([Not_sent], [Transport_failed], or
    a [Local_timeout] before the shim answered); an Execute is refused or fails
    while it holds.
    [Lane_answering] is a probe that answered or a dispatch the shim replied
    to, whether or not the command succeeded. A failure of the payload or the
    shim's refusal does not make the lane fail.
    [Lane_other_build] is a request that was not sent because the guest runs
    another build's agent ({!Preflight_other_build}). A request that starts no
    guest finds this after an upgrade, until the Keeper's next Execute
    replaces the guest. A replacement that does not start is not a request,
    so {!Keeper_guest_start_failure} keeps it. *)
type lane_standing =
  | Lane_answering of { at : float }
  | Lane_failed of
      { at : float
      ; endpoint : string
      ; detail : string
      }
  | Lane_other_build of
      { at : float
      ; endpoint : string
      }

val lane_standing : base_path:string -> keeper_name:string -> lane_standing option
(** The newest {!lane_standing} this process recorded for the Keeper of that
    workspace, on any endpoint it used. [None] before the Keeper's first probe or dispatch and
    after a server restart. Reads one in-memory list: it names no endpoint, so
    it parses no configuration and asks nothing of the remote, and it is safe
    to call for every Keeper on every status read. A Keeper that stops
    dispatching keeps its last standing, so a [Lane_failed] is the last
    observation and not a fresh probe. *)

(** Whether the shim confirmed, on the front of its stderr, that it accepted
    this request. Evidence kept beside an unknown effect for the operator and
    for measuring how many unknowns never reached the shim; no classification
    reads it. [Acceptance_not_asked] is a shim that does not advertise the
    frame, so its absence says nothing. *)
type acceptance_evidence =
  | Acceptance_not_asked
  | Acceptance_not_read
  | Acceptance_read

val acceptance_name : acceptance_evidence -> string

type receipt_unavailable =
  | Request_not_sent
  | Request_withheld_at_deadline
      (** The caller's deadline left no time to start the request, or came
          before the machine had used the time it has to get ready, so no byte
          of the request was written. A later call may start; a [Request_not_sent]
          refusal of the request itself would refuse it again. *)
  | Connection_not_ready
      (** The SSH connection did not open, or the machine did not say on it
          in the time it has that it was ready, so no byte of the request was
          written. A later call can find another connection. *)
  | Transport_unavailable of acceptance_evidence
  | Peer_receipt_missing
  | Invalid_receipt of string
  | Shim_refused_without_receipt

val receipt_unavailable_name : receipt_unavailable -> string
(** The reason alone, without the evidence or the detail it carries. *)

type execution_observation =
  | Execution_observed of Exec_ssh_protocol.execution_receipt * Exec_ssh_protocol.trailer
  | Execution_unavailable of receipt_unavailable

val execution_observation_to_yojson : execution_observation -> Yojson.Safe.t
(** The receipt as a tool result and the tool-call ledger show it.
    [outcome.refused_socket_calls] counts the calls the box refused and
    recorded because they make a socket, or an io_uring that could make one.
    With none recorded the field is absent, which does not prove that none
    was refused: a [Guest_local] run, an older shim and a kernel without
    seccomp user notifications refuse without recording. *)

(** Internal preparation/ownership port shared by the interactive runner.
    A prepared request is bound to its endpoint; its carrier, payload argv,
    mode, environment, cwd and jail do not change while waiting for a lease. *)
module Stdio_request : sig
  type endpoint = t
  type t

  type refusal =
    | Docker_unavailable
    | Mode_unavailable of string
    | Invalid_request of string
    | Probe_unavailable of string
    | Interactive_unavailable of
        { major : Exec_ssh_protocol.major; capabilities : string list }
    | Effect_box_unavailable of string
        (** an [Effect] request to a shim that does not offer the Effect box,
            or did not say; the text names the repair *)

  val prepare :
    ?mode:Exec_ssh_protocol.mode -> timeout_sec:float -> endpoint ->
    argv:string list -> env:string array -> cwd:string option ->
    (t, refusal) result
  (** Pure capture and protocol validation, including finite positive payload
      and computed host budgets, and the Guest connect budget when applicable.
      Docker is refused before probing or spawning. Guest socket identity
      and process launch inputs are frozen here; no carrier fallback. *)

  type binding
  type binding_error = Owner_mismatch | Payload_argv_mismatch

  val binding :
    t -> base_path:string -> keeper_name:string -> expected_argv:string list ->
    (binding, binding_error) result
  (** The prepared request's semantic identity after checking its actual
      workspace/Keeper and payload argv against the caller's expected owner
      and declaration. Blank owner names are refused. Values are compared
      exactly, without path normalization or argv rewriting.

      Preparation freezes the SHA-256 and byte length of the actual encoded
      V3 Interactive frame with acceptance disabled. The binding also captures
      carrier arguments or Guest address/expected owner, ordered carrier-env
      digest, endpoint route/policy digest and host budget. Accessors never
      reread the environment, registry or probe. No environment values or
      encoded frame bytes are persisted by this representation.

      This identifies the invocation recipe, not executable/dependency/key
      contents, resolved executable lookup, physical cwd or a Guest inode.
      Ambient executable PATH lookup and host cwd are not captured here;
      relative paths retain their existing lookup semantics. It grants no
      dispatch, approval, source-byte or workspace ownership authority. *)

  val binding_to_json : binding -> Yojson.Safe.t
  val binding_of_json : Yojson.Safe.t -> (binding, string) result
  (** Strict data-only codec: schema [keeper-stdio-binding.v1], exact fields
      and types, lowercase SHA-256 digests, positive frame length and finite
      positive budgets. Budgets also accept exact integer representations:
      the original-request store canonicalizes integral floats that way.
      Lossy or noncanonical integer forms are refused. Unknown/duplicate
      fields or carrier kinds are refused. The
      decoder creates no request, runtime, process, socket or execution handle. *)

  val validate_binding :
    binding -> base_path:string -> keeper_name:string -> expected_argv:string list ->
    (unit, binding_error) result
  (** Check the decoded binding's owner/argv metadata against an original's
      owner and declaration. This does not authenticate its frame digest or
      inspect live state. *)

  val matches_binding : t -> binding -> bool
  (** Compare every captured semantic field with a freshly prepared request.
      A match alone is neither live filesystem identity nor retry authority. *)

  type carrier =
    | Process of
        { argv : string list
        ; env : string array
        ; ready_within_sec : float option
          (** [Some] for OpenSSH: the frame waits this long for
              {!ready_line}, and [budget_sec] counts from that line *)
        }
    | Guest of { agent : agent_socket; connect_budget_sec : float }

  type runtime = Process_runtime | Guest_runtime
  val runtime : t -> runtime
  (** Runtime required by the frozen carrier. Allows a caller to obtain its
      context before acquiring the lease or starting even a control probe. *)

  type launch = private
    { carrier : carrier
    ; frame : string
    ; budget_sec : float
    ; acceptance_frame : bool
    ; admit_ready : (unit -> unit) option
        (** After the SSH ready line, before writing the frame. A Firecracker
            pool takes its shared command slot here. *)
    }

  val with_lease : t -> (launch -> 'a) -> ('a, refusal) result
  (** Holds this connection's lease through callback completion and carrier
      cleanup. A pool additionally holds the endpoint's command slot from
      [admit_ready] through that cleanup. Requires a decoded V3 probe with the exact
      interactive-stdin capability; a failed probe never assumes a version.
      An [Effect] request also requires the shim to offer the Effect box.
      The launch environment is a fresh copy of the prepared snapshot. *)

  type completion =
    { dispatch : dispatch_record
    ; execution : execution_observation
    }

  type terminal =
    | Local_status of Unix.process_status
    | Guest_exit of Exec_ssh_protocol.Relay.exit_status

  val complete :
    t -> terminal:terminal -> raw_stderr:string ->
    prior:execution_observation -> completion
  (** Settle this invocation's actual carrier status and final shim trailer.
      A guest exit is the relay's actual shim status, never a local process.
      A terminal from the wrong carrier is an invalid receipt.
      The trailer major and any execution receipt mode must match the captured
      request. A mismatch leaves execution unavailable and records a trailer
      disagreement, never evidence that the requested sandbox was applied. *)

  val record_incomplete : t -> failure:dispatch_failure -> detail:string -> unit
end

type stdout_mode = Text_capture | Binary_bytes
(** [Text_capture] keeps stdout in the bounded head/tail capture.
    [Binary_bytes] collects every raw stdout chunk without those limits. Both
    carry the endpoint's bytes unchanged. *)

val dispatch_overhead_sec : t -> float
(** What a deadline must leave beyond a request's payload time on this
    endpoint: the shim's bounded drain grace, and for a guest of this host the
    time to connect. An OpenSSH endpoint may have to log in or boot a VM first.
    That takes what it takes, and the payload gets what is left. *)

val runner :
  ?purpose:dispatch_purpose ->
  ?stdout_mode:stdout_mode ->
  ?mode:Exec_ssh_protocol.mode ->
  ?live_paths:bool ->
  ?capture_dir:string ->
  ?on_receipt:(execution_observation -> unit) ->
  ?deadline:Monotonic_deadline.t ->
  timeout_sec:float -> t -> Masc_exec.Sandbox_target.runner
(** Construct a Shell IR runner. [purpose] defaults to [Keeper_command] and
    affects only the last command shown in the lane report.
    [mode] is the box the request asks the shim
    to build, {!Exec_ssh_protocol.Effect} when omitted; a caller passes
    [Observe] or [Guest_local] only for an endpoint {!observe_supported}
    answered yes for. Docker accepts only [Observe], even when called without
    an explicit mode. This Keeper microVM runner rejects [Guest_local] before sending a request;
    [Effect] and [Observe] retain their existing behavior.

    [live_paths] asks the shim to tell the payload which paths below the
    request root live processes use ({!Exec_ssh_protocol.live_paths_env_name}).

    An [Effect] request is sent only to a shim whose probe offers
    [effect_box]. A shim without it, or one whose probe failed, gets
    nothing: the call ends [Transport_failed] with [Request_not_sent]. A shim
    that last answered without the box is probed again on each call, so a
    replaced shim is used without a restart. OpenSSH and guest requests use the Keeper workspace as
    both request root and default cwd; Docker uses its already-resolved workdir.
    The local wall-clock budget includes the
    endpoint connect timeout and a bounded drain grace in addition to the
    remote payload timeout. An OpenSSH request starts it at the ready line
    and has {!Env_config_sandbox.Runtime.answer_timeout_sec} beyond the payload
    timeout. With a [deadline] it is the payload timeout and the drain grace alone.

    With [capture_dir], a delivered result carries [output_files] below it:
    both payload streams as far as the shim sent them, beside the bounded
    previews. Output still on its way when the shim's drain grace ended is
    missing from them, and the result does not say so. A payload that its time
    budget stopped carries them too. A failed lane carries [None] and leaves no
    files; a cancelled call leaves its partial ones, as
    {!Process_output_capture.with_capture} does.

    The requests to an OpenSSH endpoint share one connection
    ({!Keeper_ssh_connection}): a request takes a channel slot, opens the
    connection when there is none, and is written only after the machine
    printed {!ready_line} on it. For a Firecracker pool the channel belongs
    to this Keeper's connection. The command also takes a pool slot after
    the ready line, before any request bytes are sent. An open connection has
    {!Env_config_sandbox.Runtime.answer_timeout_sec} for that line. With a
    [deadline] the wait also ends once only the payload time and the drain
    grace are left. A request that did not get that far ends
    [Transport_failed] with [Connection_not_ready], and the lane keeps the
    failure, unless it was the [deadline] that ended the wait. The slot is free again when the request's [ssh] is gone, which
    can be after a cancelled call has returned. A caller outside the domain of
    the server's root switch is refused.

    [on_receipt] receives only this runner call's response evidence. The caller
    owns its collection; a report's [last_dispatch] is never consulted.
    Final control frames are retained independently of the bounded payload
    stderr preview, so a large Observe receipt is not parsed from clipped text.

    With [deadline], each call waits for the endpoint's first version probe
    and for one of its shared session slots only while [deadline] still
    leaves more than {!dispatch_overhead_sec}, since a slot taken later could
    not start the request. The payload time is then the smaller of
    [timeout_sec] and the time left after {!dispatch_overhead_sec}. An OpenSSH
    request also opens its connection within that wait. Its machine may then
    take until the deadline, or [answer_timeout_sec], to be ready for the
    command, and the payload gets what is left. A call that cannot start in time ends [Transport_failed]
    with [Request_withheld_at_deadline] and records no lane failure. So does
    one whose machine was not ready by a deadline that came before
    [answer_timeout_sec].

    The probe keeps its own timeout rather than the caller's deadline: every
    Keeper on the endpoint reads its answer, and a probe that timed out would
    record a lane failure for all of them. If the call running the probe
    reaches the end of its wait, that probe is cancelled instead. A cancelled
    probe records neither an answer nor a failure, and the next call waiting
    for the probe runs its own. The cancelled call can return up to the probe
    child's two-second exit grace after its wait ends. *)

type check_box
(** An endpoint as a group check run uses it (RFC "A production template
    brings qualified desks and typed checks", D3): no Keeper owns the
    requests. They carry no [GH_CONFIG_DIR] and no commit names, only
    [GIT_TERMINAL_PROMPT=0], and they leave every Keeper's lane standing as it
    was. The endpoint's session ceiling and probe are shared with any other
    value built for the same declaration. *)

val of_check_box : base_path:string -> openssh -> check_box

val check_box_remote_root : check_box -> string
(** The declaration's [remote_root], below which every request is jailed. *)

val check_box_runner :
  ?stdout_mode:stdout_mode ->
  ?on_receipt:(execution_observation -> unit) ->
  ?deadline:Monotonic_deadline.t ->
  request_root:string ->
  timeout_sec:float ->
  check_box ->
  (Masc_exec.Sandbox_target.runner, string) result
(** A runner whose requests are jailed at [request_root], which is also the
    default cwd; a passed cwd must be [request_root] or below it, as a remote
    absolute path. [Error] when [request_root] is relative or not the
    endpoint's [remote_root] or below it, so a run cannot reach above the
    root the operator declared. Requests run in [Effect] mode. *)

val bootstrap_keeper_control_root :
  timeout_sec:float -> t -> Masc_exec.Sandbox_target.run_outcome
(** Create an OpenSSH Keeper's control root with one fixed [mkdir] request
    rooted at the endpoint base. Under the current per-Keeper layout this is
    also its workspace. Ordinary payloads cannot select the wider endpoint
    root. Other transports are already provisioned by their runtime and fail
    here. *)

module For_testing : sig
  val clear_preflight_cache : unit -> unit
  val run_probe : t -> (Exec_ssh_protocol.major, string) result
end
