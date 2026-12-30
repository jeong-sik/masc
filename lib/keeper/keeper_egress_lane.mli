(** Resolving one keeper's egress allowlist from runtime.toml.

    The same resolution {!Keeper_sandbox_ssh} does for an endpoint name, for
    the other half of the policy lane: a keeper names [network_mode =
    "policy"] and this reads what that mode permits it to reach. *)

val resolve_config_path : base_path:string -> keeper_name:string -> (string, string) result
(** The workspace's runtime.toml, or why a policy lane cannot start: the
    workspace holds none. Asked once, when the lane starts; every request
    after that reads the file at this path. *)

val read_allowlist
  :  config_path:string
  -> keeper_name:string
  -> (Egress_host.rule list, string) result
(** The rules for [keeper_name] as [config_path] currently spells them, or a
    typed reason they cannot be read.

    An absent [\[egress.keepers.<name>\]] table is [Ok \[\]], not an error:
    an empty allowlist is a keeper that reaches nothing, which is a coherent
    thing to declare by omission and is what the lane does anyway when a
    listener has no rules. A missing or unparsable runtime.toml is an error,
    because then nothing is known -- including whether an allowlist was
    meant. The caller decides what to serve while that lasts. *)

val open_rules
  :  base_path:string
  -> keeper_name:string
  -> on_unreadable:(string -> unit)
  -> (int * (unit -> Egress_proxy_net.ruleset), string) result
(** Return the initial count and the per-request reader for this workspace.
    The first read must succeed. Later read failures serve the most recent
    valid rules and report their freshness with each decision. *)

val request_line_read_timeout_s : float
(** How long a connected client has to send its CONNECT line. Bounds a client
    that connects and says nothing; it does not bound an admitted tunnel,
    which may be long-lived. *)

type socket = private { path : string; device : int; inode : int }

type endpoint =
  { transport : Keeper_microvm_backend.policy_transport
  ; socket : socket
  ; auth : string
  }
(** The private Unix socket the Keeper's proxy listens on, and how the guest
    reaches it: mounted in an Apple guest, or the target of Firecracker's
    vsock. The credential belongs to this listener only. *)

val guest_environment : auth:string -> (string * string) list
(** The proxy variables of a guest: its agent's loopback port, with the
    listener's credential. *)

val client_stream : Keeper_microvm_backend.policy_transport -> Egress_proxy_net.client_stream
(** How the bytes of a guest arrive at its listener. *)

type listener_change = Keep_listener | Restart_lane | Unsupported_policy

val listener_change
  :  backend:Keeper_microvm_backend.t option
  -> mode:Keeper_types_profile_sandbox.network_mode
  -> endpoint option
  -> listener_change
(** Only [Keep_listener] can wait for the next turn. Restarting a lane
    cannot supply a transport that its runtime does not implement. *)

val with_listener
  :  net:[> 'tag Eio.Net.ty] Eio.Net.t
  -> transport:Keeper_microvm_backend.policy_transport
  -> slot:endpoint option Atomic.t
  -> (endpoint -> 'tag Eio.Net.listening_socket_ty Eio.Resource.t -> 'a)
  -> 'a
(** Publish a fresh authenticated route while its socket is open. Closing a
    listener withdraws only its own route, including on cancellation. *)
