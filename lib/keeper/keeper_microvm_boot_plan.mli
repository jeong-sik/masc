(** Pure requested Apple guest identity and comparison with runtime facts.
    This module grants no start/adopt/delete authority. The lifecycle caller
    must also validate the guest's credential snapshot and shim before adoption. *)

type guest_mount =
  | Tmpfs of { destination : string }
  | Host_dir of { source : string; destination : string; read_only : bool }
  | Named_volume of { name : string; destination : string }

type network =
  | Network_none
  | Network_inherit
  | Network_policy of { socket : string }
      (** no network: the host socket of the lane's proxy, mounted at
          {!Exec_ssh_protocol.Relay.policy_socket_path} *)

type published_socket =
  { host_path : string  (** where the host connects *)
  ; guest_path : string  (** the guest's unix socket the runtime relays to *)
  }
(** One [container run --publish-socket host_path:guest_path]. *)

(** A capability given back after [Drop_all_capabilities]: what a guest agent
    needs to bind its sockets as root, remount [/] read-only and drop to the
    Keeper's ids. *)
type capability =
  | Cap_setuid
  | Cap_setgid
  | Cap_sys_admin
  | Cap_net_bind_service  (** the loopback port of a policy guest's proxy *)

val capability_to_string : capability -> string
(** The name [container run --cap-add] takes and [container inspect] reports
    back ([capAdd]), e.g. ["CAP_SYS_ADMIN"]. *)

type t =
  { image : string
  ; guest_size : Keeper_microvm_guest_size.t
  ; user : string
  ; working_directory : string
  ; command : string list
  ; mounts : guest_mount list
  ; isolation : Keeper_microvm_backend.guest_constraint list
  ; capabilities_added : capability list
  ; published_sockets : published_socket list
  ; network : network
  ; environment : (string * string) list
  ; labels : (string * string) list
  }
(** [environment] and [labels] contain only stable requested values. DNS,
    the proxy variables, owner PID and start time belong to boot execution,
    not to the plan. Credential mount paths are those of the guest snapshot.
    [command] is the exact init process: a nonempty executable followed by its
    arguments. Boot overrides the image entrypoint with that executable.
    [capabilities_added] are given back after [Drop_all_capabilities]. *)

val label_key : string

type socket_path_problem =
  | Not_absolute
  | Contains_colon  (** [--publish-socket] separates the two paths with [:] *)
  | Too_long of
      { bytes : int
      ; limit : int
      }  (** over the unix socket path limit of the side that binds it *)

type invalid_plan =
  | Missing_executable
  | Duplicate_environment_key of string
  | Duplicate_label_key of string
  | Duplicate_mount_destination of string
  | Duplicate_constraint of Keeper_microvm_backend.guest_constraint
  | Duplicate_capability of capability
  | Capabilities_without_drop_all
  | Duplicate_published_socket of string
  | Invalid_published_socket of
      { path : string
      ; problem : socket_path_problem
      }
  | Invalid_policy_socket of
      { path : string
      ; problem : socket_path_problem
      }
  | Invalid_environment_key of string
  | Invalid_label_key of string
  | Reserved_plan_label of string
  | Unexpected_lifecycle_label of string
  | Duplicate_lifecycle_label of string
  | Execution_environment_collision of string

val validate : t -> (unit, invalid_plan list) result
(** Pure admission before canonical identity or argv can be used as authority.
    Rejects duplicate keys/destinations/constraints, including collisions with
    constraint-provided scratch mounts. Stable labels cannot contain the plan
    digest, owner PID or start time. Capabilities are given back only after
    [Drop_all_capabilities]. A published socket's paths are absolute, carry no
    [:], and fit the unix socket path limit of the side that binds them: 103
    bytes on the macOS host, 107 in the Linux guest. Error lists are
    nonempty. *)

val validate_boot :
  plan:t -> lifecycle_labels:(string * string) list ->
  execution_environment:(string * string) list -> (unit, invalid_plan list) result
(** Also forbids lifecycle metadata overriding stable labels, or execution
    routing variables colliding with stable requested environment keys. *)

val invalid_plan_message : invalid_plan -> string
(** Names the malformed key/constraint/destination, never environment values. *)

val digest : t -> string
(** Canonical SHA-256 for valid plans: mounts, constraints, added
    capabilities, published sockets, labels and environment do not depend on
    enumeration order. Command order is significant. A plan that adds no
    capability and publishes no socket has no entry for either. *)

val expected_mounts : t -> guest_mount list
(** Includes the scratch tmpfs requested by [Scratch_tmpfs], without asking
    callers to repeat that constraint in [mounts]. *)

type facts =
  { plan_label : string option
  ; image : string
  ; image_identity : Keeper_microvm_image_command.identity
  ; cpus : int
  ; memory_bytes : int64
  ; user : string
  ; working_directory : string
  ; command : string list
  ; mounts : guest_mount list
  ; read_only : bool
  ; cap_drop : string list
  ; cap_add : string list
  ; published_sockets : published_socket list
  ; use_init : bool  (** whether the runtime put its own init in front *)
  ; networks : string list
  ; environment : (string * string) list
  ; labels : (string * string) list
  }

type reading = Facts of facts | Unreadable of string

type difference =
  | Plan_label
  | Image
  | Resources
  | User
  | Working_directory
  | Command
  | Mounts
  | Root_filesystem
  | Capabilities
  | Published_sockets
  | Init_process
  | Network
  | Environment
  | Labels
  | Policy_route
  | Identity_snapshot

type refusal =
  | Invalid_requested_plan of invalid_plan list
  | Guest_facts_unreadable of string
  | Image_command_unavailable of string
  | Runtime_reports_other_than_asked of difference list

val refusal_message : refusal -> string
(** Operator diagnostic. Runtime disagreement names the differing fields,
    never their environment, credential or other observed/requested values. *)

type assessment =
  | Matches_plan
  | Replace of difference list
  | Refuse of refusal

type identity_reading = Identity_readable | Identity_unreadable

val differences : image_command:Keeper_microvm_image_command.t -> t -> facts -> difference list
(** Compares requested facts, allowing image-provided extra environment
    variables and runtime/transient labels. Never logs credential values. *)

val assess :
  plan:t -> policy_environment:(string * string) list ->
  identity_reading:identity_reading ->
  image_command:(Keeper_microvm_image_command.t, string) result -> reading -> assessment
(** An absent/different plan label permits replacement. With the same label,
    unreadable/different runtime facts refuse while preserving the guest.
    A stale policy route permits replacement independently of the stable
    digest. After the label and route checks, an unreadable identity permits
    replacement before same-label runtime differences are considered. Unreadable
    facts always refuse. A same-plan readable identity also requires actual image
    metadata bound to that guest's descriptor/platform. Metadata failure refuses
    without replacing the guest. The renderer overrides the image's OCI
    entrypoint with the requested executable, so runtime argv must equal
    [plan.command] exactly. Image metadata still binds descriptor/platform;
    an image's default entrypoint cannot authorize a command prefix.
    [Matches_plan] is a comparison result, not lifecycle authority. *)
