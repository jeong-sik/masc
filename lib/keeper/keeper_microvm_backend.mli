(** Which microVM runtime serves the [Micro_vm] sandbox profile.

    The profile says a keeper's tree lives on a guest behind a hypervisor
    boundary ([Endpoint_owned], network closed by default, reads and writes
    over the remote lane). It does not say which runtime provides that guest,
    and until RFC-0405 one runtime was assumed: Apple's [container], which
    exists only on macOS 26+.

    Container-only builders take [container], so a Firecracker guest cannot
    be booted with container run flags or entered with a container exec. *)

type _ runtime =
  | Apple_container : 'a runtime
  | Microsandbox : 'a runtime
  | Nerdctl_kata : 'a runtime
  | Firecracker : [ `All ] runtime

type t = [ `All ] runtime
type container = [ `Container ] runtime

type policy_transport = Mounted_socket | Guest_vsock

val policy_transport : t -> policy_transport option
(** Only a runtime with a measured proxy route may open a listener. *)

val container : t -> container option
(** Narrow a backend only where a container CLI is required. *)

val to_string : 'a runtime -> string
val of_string : string -> t option
val all : t list

val valid_strings : string list
(** The accepted spellings, for a schema mirror and for a refusal that can
    name what it would have taken. *)

val kata_containerd_shim : string
(** Containerd runtime identity used for Kata boot and inventory scoping. *)

val run_runtime_args : container -> string list
(** Extra argv the boot needs to get a microVM rather than whatever the CLI
    would default to. Apple's [container] and [msb] are microVM runtimes by
    construction and answer none; [nerdctl] drives containerd, whose default
    is a shared-kernel runtime, so the Kata shim has to be named or the guest
    would be a container wearing this profile's name. *)

val cli_name : 'a runtime -> string
(** The executable this backend drives. A backend whose CLI is absent is
    refused rather than substituted, so the name reaches the refusal. *)

(** How a runtime takes a build recipe.

    Each of these keeps its own image store, so an image built into Docker's
    is invisible here — which is what makes "build it first" an instruction
    that has to name the runtime. Read off each CLI rather than assumed from
    a family resemblance. *)
type recipe_delivery =
  | Imports_kernel_rootfs  (** A Linux kernel and an ext4 root disk. *)
  | On_stdin
      (** [build -t <tag> -]: Docker's grammar, recipe on stdin, no context. *)
  | In_a_context_directory
      (** [build -t <tag> -f <file> <dir>]. [container build --help] states
          "USAGE: container build [<options>] [<context-dir>]" and offers
          [-f <path>]; it has no [-], so the recipe must be a file on disk. *)
  | Builds_no_images
      (** [msb --help] (0.6.16) lists pull, load, save and image under Images
          and no build at all. An image reaches it as a tar. *)

val recipe_delivery : t -> recipe_delivery
(** How this backend's CLI takes a build recipe. *)

(** The runtimes whose guests take each keeper request as one [exec] of the
    shim. Apple's [container] is not one of them ({!request_delivery}). *)
type exec_runtime =
  | Microsandbox_exec  (** [msb exec] *)
  | Nerdctl_kata_exec  (** [nerdctl exec] into the Kata pod *)

(** How a keeper request reaches the shim in a running guest. The runtime
    decides; a keeper TOML has no key for it. *)
type request_delivery =
  | Firecracker_agent  (** Connect to a specific VM generation over vsock. *)
  | Guest_agent
      (** The guest's first process is the shim's agent
          ([masc-exec-shim --serve]), and the runtime publishes its socket on
          the host ([container run --publish-socket]). Each request is one
          connection to that socket. *)
  | Exec_per_request of exec_runtime
      (** One [exec] of the shim per request, through the runtime's CLI. *)

val request_delivery : t -> request_delivery
(** Apple publishes the agent's Unix socket. Firecracker multiplexes a
    guest vsock port on a host Unix socket. msb and nerdctl exec the shim. *)

val default_for_host : unit -> t option
(** The backend to assume when a keeper declares [Micro_vm] without naming
    one. [Some Apple_container] on macOS, where that runtime is the platform
    answer; [None] elsewhere, so a keeper on a host with no assumed backend
    is refused at boot instead of silently taking a different isolation than
    the one it declared. *)

(** {2 What the boot asks the runtime to guarantee} *)

type guest_constraint =
  | Drop_all_capabilities  (** No capability is retained inside the guest. *)
  | Read_only_rootfs  (** The guest's root filesystem rejects writes. *)
  | Remove_on_exit
      (** The runtime removes the guest when its process exits, so a guest
          left behind by a host reboot does not hold the name. *)
  | Scratch_tmpfs
      (** An in-memory filesystem at {!scratch_guest_root}, so the shim has
          somewhere to make a boxed request's scratch while the rootfs stays
          read-only. *)

val scratch_guest_root : string
(** {!Exec_ssh_protocol.default_scratch_root}: the path the boot mounts the
    scratch filesystem at, and where the shim makes its scratch when its
    config names no [scratch_root]. One constant, so the mount and the shim
    agree without the host writing the key. *)

val all_guest_constraints : guest_constraint list
(** Every guarantee, so a caller asks for the set rather than typing it and
    a boot cannot quietly ask for fewer than the lane documents. *)

val guest_constraint_to_string : guest_constraint -> string
(** The spelling that reaches a refusal message and the guest's drop label. *)

type constraint_class =
  | Isolation
  | Lifecycle
  | Observation

val constraint_class : guest_constraint -> constraint_class
(** [Isolation] for a guarantee whose absence weakens the sandbox the profile
    was chosen for; the boot refuses rather than run without one. [Lifecycle]
    for one teardown covers by other means; the boot records the drop on the
    guest and continues. [Observation] for one only the observe lane needs:
    without it the shim answers an observe request with
    [observe_scratch_error] and the gate hands that request to the judge, so
    the boot records the drop the same way and continues. *)

type constraint_argv =
  | Expressed of string list  (** The tokens this runtime spells it with. *)
  | Not_expressible of string
      (** Why this runtime cannot say it, in the operator's words. *)

val run_constraint_argv : container -> guest_constraint -> constraint_argv
(** How one runtime spells one guarantee on the detached Keeper [run], or why
    it cannot. nerdctl 2.3.5 rejects [--rm] together with [-d], so its
    [Remove_on_exit] is recorded as dropped; explicit teardown and the
    abandoned-guest sweep own removal.
    Every pair is enumerated: a runtime added later has to answer each
    guarantee rather than inherit a default that would drop it. *)

val command_separator : container -> string list
(** What has to sit between this CLI's own arguments and the command the
    guest runs. [\["--"\]] for [msb], which otherwise reads the first word of
    the command as another option and stops; empty for [container] and
    [nerdctl], which take the command bare. *)

val exec_stdin_args : container -> string list
(** How this CLI is told to keep stdin open on an exec. [\["-i"\]] for
    [container] and [nerdctl]; [\["--stream"\]] for [msb], which rejects [-i]
    and spells the same thing without a PTY. *)
