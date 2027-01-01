(** Sandbox configuration SSOT.

    This module is the authoritative source for sandbox env settings + hardcoded
    constants used by keeper sandbox and docker playground execution
    paths — one typed surface so:

    1. Tests pin the default table once; drift is a compile or test
       failure rather than a silent budget shift.
    2. The {!Shell_timeout} sub-module exposes the typed-bucket
       pattern for shell timeout buckets. *)

(** {1 Hardening — security policy and resource limits} *)
module Hardening : sig
  (** The four limits below are [runtime.toml] settings under [[sandbox]]. Their
      defaults are in the runtime.toml this build carries. A process that never
      runs the boot load, such as a test executable, reads the [*_env] name. *)

  val pids_limit_env : string
  val pids_limit_toml_key : string
  val min_pids_limit : int

  val pids_limit : unit -> int
  (** Docker [--pids-limit].  Floored at 32. *)

  val nofile_limit_env : string
  val nofile_limit_toml_key : string
  val min_nofile_limit : int

  val nofile_limit : unit -> int
  (** Soft and hard [nofile] inside the container.  Floored at 1024. *)

  val memory_env : string
  val memory_toml_key : string

  val memory : unit -> string
  (** Docker [--memory] string (e.g. ["2g"], ["512m"]). *)

  val tmpfs_size_env : string
  val tmpfs_size_toml_key : string

  val tmpfs_size : unit -> string
  (** Writable [/tmp] tmpfs size inside the read-only rootfs. *)

  val read_only_rootfs_args : string list
  (** The docker flags that mount the container root read-only. *)

  val seccomp_profile_env : string
  val seccomp_profile_toml_key : string

  val seccomp_profile : unit -> string
  (** Path to seccomp JSON profile.  Empty string disables seccomp
      enforcement.
      [runtime.toml] [sandbox.seccomp_profile]; the default is in the
      runtime.toml this build carries. *)

  val require_rootless_env : string
  val require_rootless_toml_key : string

  val require_rootless : unit -> bool
  (** Fail closed unless Docker reports rootless mode support.
      [runtime.toml] [sandbox.require_rootless]; the default is in the
      runtime.toml this build carries. *)

  val require_userns_env : string
  val require_userns_toml_key : string

  val require_userns : unit -> bool
  (** Fail closed unless Docker reports userns support.
      [runtime.toml] [sandbox.require_userns]; the default is in the
      runtime.toml this build carries. *)
end

(** {1 Runtime — image and execution mode} *)
module Runtime : sig
  val microvm_remove_timeout_sec_env : string
  val microvm_remove_timeout_sec_toml_key : string

  val microvm_remove_timeout_sec : unit -> float
  (** How long to wait for a microvm guest to be removed, floored at 30s.
      Removing one is a VM shutdown: measured at 63-67s, against a Cleanup_rm
      bucket of 10s and an Io bucket of 30s that were both sized for docker.
      [runtime.toml] [sandbox.microvm_remove_timeout_sec]; the default is in
      the runtime.toml this build carries. *)

  val answer_timeout_sec_env : string
  val answer_timeout_sec_toml_key : string

  val answer_timeout_sec : unit -> float
  (** How long a sandbox may take to come up, or leave a login or a command
      without an answer, before it counts as hung. A host without a free CPU
      is only slow: on one Mac on 2026-12-31 a cleanup that had to boot its
      Firecracker guest took up to 34 seconds, and one guest was not up after
      58. [runtime.toml] [sandbox.answer_timeout_sec]; the default is in the
      runtime.toml this build carries. *)

  val microvm_connect_timeout_sec_env : string
  val microvm_connect_timeout_sec_toml_key : string

  val microvm_connect_timeout_sec : unit -> int
  (** How long one request may wait for a running microVM guest on this
      machine to take its connection. An SSH endpoint declares its own
      [connect_timeout_sec]. [runtime.toml]
      [sandbox.microvm_connect_timeout_sec]; the default is in the
      runtime.toml this build carries. *)

  (** Why a text cannot be a guest's nameserver. Each case is an address that
      means something on the host and nothing inside the guest. *)
  type nameserver_refusal =
    | Not_an_address
    | Zone_scoped
        (** [fe80::1%en0]: the zone names an interface of the host, and the
            guest has no such interface. *)
    | Unspecified
        (** [::], [0.0.0.0], or anything in [0.0.0.0/8]. *)
    | Loopback
        (** Inside the guest this is the guest itself. *)
    | Link_local
        (** [fe80::/10] or [169.254.0.0/16]: reachable only over the link the
            host is attached to. *)
    | Multicast

  val nameserver_of_string : string -> (Ipaddr.t, nameserver_refusal) result
  (** The address in [text] once surrounding blanks are dropped, or the reason
      it cannot be handed to a guest. Nothing else is accepted: a host name is
      [Not_an_address], because the guest would have to resolve it with the
      resolver it is being given. *)

  val nameserver_refusal_to_string : nameserver_refusal -> string
  (** A phrase that completes "<text> ...", for the operator. *)

  val first_nameserver_of : string -> string option
  (** The first [nameserver] line of a resolv.conf's text. Blanks and tabs
      separate the fields, and anything after the address is ignored. *)

  val microvm_dns_configured : string -> (Ipaddr.t option, string) result
  (** What a [sandbox.microvm_dns] value names. Blank is unset, [Ok None]. A
      value that is set and is not an address a guest can use is [Error],
      saying why without naming the key. runtime.toml validation and
      {!microvm_dns_from} both decide by this. *)

  val microvm_dns_from :
    configured:string -> host:string option -> (Ipaddr.t, string) result
  (** The resolution rule behind {!microvm_dns}, with both inputs given.
      [configured] counts as unset when blank, and then [host] -- the host's
      first resolver -- decides. A [configured] value that is set and is not
      a usable address is [Error], never replaced by [host]: the operator
      named a resolver, and booting on another would say nothing. A [host]
      resolver the guest cannot use, or none at all, is [Error] naming
      [sandbox.microvm_dns] as the way out. *)

  val microvm_dns : unit -> (Ipaddr.t, string) result
  (** The nameserver a microvm guest on the default network is booted with:
      [runtime.toml] [sandbox.microvm_dns], else the host's first
      [/etc/resolv.conf] nameserver, through
      {!microvm_dns_from}. runtime.toml is read once at boot, so a change to
      the key takes a server restart. *)

  val microvm_dns_effective_from :
    configured:string -> host:string option -> (Ipaddr.t option, string) result
  (** What the settings surface shows for the setting. [Error] only for a
      [configured] value that is set and is not a usable address: that is the
      operator's input, and the surface reports it as a configuration error.
      An unset value shows the host's resolver, or [None] when a guest cannot
      use the host's; {!microvm_dns_host_problem_from} says why. It is not
      [Error] then: the surface is read for every setting before runtime.toml
      is applied, and a host whose resolver a guest cannot use must still let
      the file that names the fix load. The guest's boot refuses instead,
      through {!microvm_dns}. *)

  val microvm_dns_effective : unit -> (Ipaddr.t option, string) result
  (** {!microvm_dns_effective_from} over the process setting and the host's
      resolv.conf. *)

  val microvm_dns_host_problem_from : configured:string -> host:string option -> string option
  (** Why a guest cannot copy the host's resolver while the setting is unset.
      [None] when it can, and when the setting holds a value of its own. *)

  val microvm_dns_host_problem : unit -> string option
  (** {!microvm_dns_host_problem_from} over the process setting and the host's
      resolv.conf. *)

  val microvm_memory_toml_key : string
  val microvm_cpus_toml_key : string
  (** The runtime.toml keys of the workspace guest size. What a guest boots
      with when neither the keeper nor the workspace names a size is under
      these keys in the runtime.toml this build carries. *)

  val microvm_memory_configured :
    string -> (Keeper_microvm_guest_size.memory option, string) result
  (** What a [sandbox.microvm_memory] value names. Blank is unset, [Ok None]. A
      value that is set and is not a guest memory size is [Error], saying why
      without naming the key. runtime.toml validation and {!microvm_memory}
      both decide by this. *)

  val microvm_memory : unit -> (Keeper_microvm_guest_size.memory, string) result
  (** The workspace's guest memory: [runtime.toml] [sandbox.microvm_memory],
      else the same key in the runtime.toml this build carries. The process
      environment is not read. Blank counts as unset. A set value that does
      not parse is [Error] naming the key, never the default. The guest holds
      this allocation for its whole keeper lifetime -- size it for the
      heaviest build the keeper runs, not the average turn. *)

  val microvm_cpus : unit -> (Keeper_microvm_guest_size.cpus, string) result
  (** The workspace's guest CPU count: [runtime.toml] [sandbox.microvm_cpus],
      else the same key in the runtime.toml this build carries. The process
      environment is not read. Same blank and refusal rules as
      {!microvm_memory}. *)

  val firecracker_worker_memory_toml_key : string
  (** The runtime.toml key of the memory of the Linux worker MASC sets up on a
      Mac for its Firecracker guests. *)

  val firecracker_worker_linux_mib : int
  (** What Linux and the workspace service keep of that memory. The guests
      split the rest. *)

  val firecracker_worker_memory_configured :
    string -> (Keeper_microvm_guest_size.memory option, string) result
  (** What a [sandbox.firecracker_worker_memory] value names. Blank is unset,
      [Ok None]. Not a memory size, or less than 2 GiB, is [Error]. *)

  val firecracker_worker_memory_default :
    unit -> (Keeper_microvm_guest_size.memory, string) result
  (** The size in the runtime.toml this build carries. A new worker gets it
      when the workspace names none. *)

  val firecracker_worker_memory : unit -> (Keeper_microvm_guest_size.memory, string) result
  (** The size the settings screen shows: the workspace's own, else the
      default. Setup asks {!Managed_workspace_pool} instead, which tells the
      two apart. *)

  val microvm_guest_size :
    memory:Keeper_microvm_guest_size.memory option ->
    cpus:Keeper_microvm_guest_size.cpus option ->
    (Keeper_microvm_guest_size.t, string) result
  (** The size a keeper's guest boots with: the keeper's own [microvm_memory]
      and [microvm_cpus] where it set them, {!microvm_memory} and
      {!microvm_cpus} for the rest. The boot and the sandbox status both ask
      this, so what the dashboard shows is what the guest was given. *)

  val microvm_work_volume_size_env : string
  val microvm_work_volume_size_toml_key : string

  val microvm_work_volume_size : unit -> string
  (** Ceiling of the per-keeper work volume that holds the keeper's working
      tree; the image is sparse. [runtime.toml]
      [sandbox.microvm_work_volume_size]; the default is in the runtime.toml
      this build carries. *)

  val microvm_build_volume_size_env : string
  val microvm_build_volume_size_toml_key : string

  val microvm_build_volume_size : unit -> string
  (** Ceiling of the per-keeper build volume that holds derived [_build]
      output, `Apple_container` only; the image is sparse. The default was
      sized against one keeper's measured 87 GB of [_build] across three
      checkouts. [runtime.toml] [sandbox.microvm_build_volume_size]; the
      default is in the runtime.toml this build carries. *)

  val docker_playground_container_root_env : string
  val docker_playground_container_root_toml_key : string

  val docker_playground_container_root : unit -> string
  (** Container-side root under which keeper playground bundles are
      mounted.  Host [<base_path>/.masc/playground/<keeper>/…] maps to
      [<container_playground_root>/<keeper>/…] inside the container.
      [runtime.toml] [sandbox.docker_playground_root]; the default is in the
      runtime.toml this build carries. *)
end

(** {1 Preflight — runtime feasibility check} *)
module Preflight : sig
  val enabled_env : string
  val enabled_toml_key : string

  val enabled : unit -> bool
  (** Master switch for keeper_up / diagnostics preflight.
      Env: [MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED], then [runtime.toml]
      [sandbox.preflight_enabled]; the default is in the runtime.toml this
      build carries. *)

  (** The three SSH readiness values below are [runtime.toml] settings under
      [[sandbox]], named [ssh_preflight_*]. Their defaults are in the
      runtime.toml this build carries. A process that never runs the boot
      load, such as a test executable, reads the [*_env] name. *)

  val ssh_ttl_sec_env : string
  val ssh_ttl_sec_toml_key : string

  val ssh_ttl_sec : unit -> int
  (** How long an SSH readiness observation is reused, in seconds, for what
      the endpoint refused and for a call that may write. A check the
      endpoint did not answer is never reused. [0] disables caching, which is
      useful for deterministic tests. *)

  val ssh_read_ttl_sec_env : string
  val ssh_read_ttl_sec_toml_key : string

  val ssh_read_ttl_sec : unit -> int
  (** How long a read-only call reuses an observation that found the endpoint
      readable, in seconds. A value below {!ssh_ttl_sec} has no effect, and
      [ssh_ttl_sec = 0] still disables caching. *)

  val ssh_disk_free_min_kib_env : string
  val ssh_disk_free_min_kib_toml_key : string

  val ssh_disk_free_min_kib : unit -> int
  (** Minimum available space under the endpoint remote root, in KiB. *)
end

(** {1 Shell_timeout — typed-bucket per-command timeout SSOT}

    Per-command-class timeout buckets for the keeper sandbox shell path.
    Each bucket names a class of shell commands that share a budget. *)
module Shell_timeout : sig
  type bucket =
    | Io
        (** I/O-bound commands. 30s. *)
    | Read
        (** Read-only commands. 15s. *)
    | Cleanup_rm
        (** [docker rm -f] timeout used by turn-scoped cleanup.  10s. *)

  val bucket_key : bucket -> string
  (** Lowercase token used in env var names. *)

  val global_default_sec : float
  (** Used when the per-bucket env value is not a number (30.0s). *)

  val timeout_sec : bucket:bucket -> unit -> float
  (** Resolves the timeout for [bucket].  Lookup order:

      1. Per-bucket env [MASC_KEEPER_SHELL_TIMEOUT_<BUCKET>_SEC]; a value
         that is not a number reads as {!global_default_sec}.
      2. The bucket's own default. *)
end
