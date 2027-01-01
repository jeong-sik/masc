(** Env_config_sandbox — sandbox configuration SSOT.

    See {!Env_config_sandbox} module doc in the .mli for the full
    rationale.  Notes:

    - Fresh read per call.
    - [Shell_timeout.Cleanup_rm] is still a hardcoded literal exposed
      as a getter; it has callers, so the getter is the seam an
      env-override would use. *)

open Env_config_core

(* --------------------------------------------------------------- *)
(* Hardening                                                       *)
(* --------------------------------------------------------------- *)

module Hardening = struct
  (* pids_limit, nofile_limit, memory and tmpfs_size take their defaults from
     [sandbox] in the runtime.toml this build carries. *)
  let pids_limit_env = "MASC_KEEPER_SANDBOX_PIDS_LIMIT"
  let pids_limit_toml_key = "sandbox.pids_limit"
  let min_pids_limit = 32

  let pids_limit () =
    max min_pids_limit (get_int ~default:(Shipped_runtime_toml.int pids_limit_toml_key) pids_limit_env)

  let nofile_limit_env = "MASC_KEEPER_SANDBOX_NOFILE_LIMIT"
  let nofile_limit_toml_key = "sandbox.nofile_limit"
  let min_nofile_limit = 1024

  let nofile_limit () =
    max min_nofile_limit
      (get_int ~default:(Shipped_runtime_toml.int nofile_limit_toml_key) nofile_limit_env)

  let memory_env = "MASC_KEEPER_SANDBOX_MEMORY"
  let memory_toml_key = "sandbox.memory"

  let memory () =
    get_string ~default:(Shipped_runtime_toml.string memory_toml_key) memory_env

  let tmpfs_size_env = "MASC_KEEPER_SANDBOX_TMPFS_SIZE"
  let tmpfs_size_toml_key = "sandbox.tmpfs_size"

  let tmpfs_size () =
    get_string ~default:(Shipped_runtime_toml.string tmpfs_size_toml_key) tmpfs_size_env

  let read_only_rootfs_args = [ "--read-only" ]

  let seccomp_profile_env = "MASC_KEEPER_SANDBOX_SECCOMP_PROFILE"
  let seccomp_profile_toml_key = "sandbox.seccomp_profile"

  let seccomp_profile () =
    get_string ~default:(Shipped_runtime_toml.string seccomp_profile_toml_key) seccomp_profile_env

  let require_rootless_env = "MASC_KEEPER_SANDBOX_REQUIRE_ROOTLESS"
  let require_rootless_toml_key = "sandbox.require_rootless"

  let require_rootless () =
    get_bool ~default:(Shipped_runtime_toml.bool require_rootless_toml_key) require_rootless_env

  let require_userns_env = "MASC_KEEPER_SANDBOX_REQUIRE_USERNS"
  let require_userns_toml_key = "sandbox.require_userns"

  let require_userns () =
    get_bool ~default:(Shipped_runtime_toml.bool require_userns_toml_key) require_userns_env
end

(* --------------------------------------------------------------- *)
(* Runtime                                                         *)
(* --------------------------------------------------------------- *)

module Runtime = struct
  (* container's guest resolver points at the gateway, and the gateway
     refuses DNS from inside the guest even though the same port answers
     from the host. Without a nameserver the guest routes fine and resolves
     nothing, which reads as a dead network. So a guest on the default
     network is always handed one.

     The default is read from the host's own /etc/resolv.conf rather than
     named here. A literal was wrong on this machine: it said 1.1.1.1 while
     the host resolves through 168.126.63.1, so every guest lookup left for
     a resolver the operator had not chosen -- and a split-horizon or
     VPN-only name would simply not resolve.

     Reading it is not enough. Measured 2026-10-16: the host resolved through
     fe80::f4be:ecff:fee7:64%en0, the guest was handed that text as it stood,
     and every name lookup in every guest failed (#40915). The zone names an
     interface of the host. A resolver that means nothing in the guest is
     refused when the guest is booted, with the operator's way out named,
     instead of becoming a dead network. *)
  let first_nameserver_of contents =
    contents
    |> String.split_on_char '\n'
    |> List.filter_map (fun line ->
      let tokens =
        String.map (function '\t' -> ' ' | c -> c) line
        |> String.split_on_char ' '
        |> List.filter (fun token -> token <> "")
      in
      match tokens with
      | "nameserver" :: server :: _ -> Some server
      | _ -> None)
    |> function first :: _ -> Some first | [] -> None
  ;;

  let host_nameserver () =
    match In_channel.with_open_text "/etc/resolv.conf" In_channel.input_all with
    | contents -> first_nameserver_of contents
    | exception _ -> None
  ;;

  (* Removing a guest is a VM shutdown, not a container kill. Measured
     2026-08-28 on container 1.3.0: `container delete --force` took 66.7s,
     and stop-then-delete 63.0s. The Cleanup_rm bucket is 10s and the Io
     bucket 30s -- both were picked for docker, and either turns every
     removal into a timeout. *)
  let microvm_remove_timeout_sec_env = "MASC_KEEPER_MICROVM_REMOVE_TIMEOUT_SEC"
  let microvm_remove_timeout_sec_toml_key = "sandbox.microvm_remove_timeout_sec"

  let microvm_remove_timeout_sec () =
    max 30.0
      (get_float
         ~default:(Shipped_runtime_toml.float microvm_remove_timeout_sec_toml_key)
         microvm_remove_timeout_sec_env)
  ;;

  let answer_timeout_sec_env = "MASC_KEEPER_SANDBOX_ANSWER_TIMEOUT_SEC"
  let answer_timeout_sec_toml_key = "sandbox.answer_timeout_sec"

  let answer_timeout_sec () =
    max 1.0
      (get_float
         ~default:(Shipped_runtime_toml.float answer_timeout_sec_toml_key)
         answer_timeout_sec_env)
  ;;

  let microvm_connect_timeout_sec_env = "MASC_KEEPER_MICROVM_CONNECT_TIMEOUT_SEC"
  let microvm_connect_timeout_sec_toml_key = "sandbox.microvm_connect_timeout_sec"

  let microvm_connect_timeout_sec () =
    max 1
      (get_int
         ~default:(Shipped_runtime_toml.int microvm_connect_timeout_sec_toml_key)
         microvm_connect_timeout_sec_env)
  ;;

  type nameserver_refusal =
    | Not_an_address
    | Zone_scoped
    | Unspecified
    | Loopback
    | Link_local
    | Multicast

  (* Ipaddr's IPv6 link-local range is fe80::/64, so febf::1 and fe81::1 would
     read as global. The range is fe80::/10 (RFC 4291 2.5.6). 0.0.0.0/8 is
     "this network" (RFC 1122 3.2.1.3): Ipaddr calls only 0.0.0.0 itself
     unspecified. *)
  let host_only_refusal address =
    let normalized =
      match Ipaddr.to_v4 address with
      | Some v4 -> Ipaddr.V4 v4
      | None -> address
    in
    if Ipaddr.is_multicast normalized
    then Some Multicast
    else (
      match normalized with
      | Ipaddr.V4 v4 when Char.code (Ipaddr.V4.to_octets v4).[0] = 0 -> Some Unspecified
      | Ipaddr.V4 v4 when Ipaddr.V4.compare v4 Ipaddr.V4.broadcast = 0 -> Some Link_local
      | Ipaddr.V6 v6
        when
          let octets = Ipaddr.V6.to_octets v6 in
          Char.code octets.[0] = 0xfe && Char.code octets.[1] land 0xc0 = 0x80 ->
        Some Link_local
      | Ipaddr.V4 _ | Ipaddr.V6 _ ->
        (match Ipaddr.scope normalized with
         | Ipaddr.Point -> Some Unspecified
         | Ipaddr.Interface -> Some Loopback
         | Ipaddr.Link -> Some Link_local
         | Ipaddr.Admin | Ipaddr.Site | Ipaddr.Organization | Ipaddr.Global -> None))
  ;;

  (* The zone is looked for before parsing. Ipaddr refuses '%' as an invalid
     character, which would file a zone-scoped address under [Not_an_address]
     and lose the one fact that explains the refusal. *)
  let nameserver_of_string raw =
    let text = String.trim raw in
    if String.contains text '%'
    then Error Zone_scoped
    else (
      match Ipaddr.of_string text with
      | Error (`Msg _) -> Error Not_an_address
      | Ok address ->
        (match host_only_refusal address with
         | Some refusal -> Error refusal
         | None -> Ok address))
  ;;

  let nameserver_refusal_to_string = function
    | Not_an_address -> "is not an IP address"
    | Zone_scoped ->
      "names an interface of the host (a %zone), which a guest does not have"
    | Unspecified -> "is the unspecified address or on 'this network' (0.0.0.0/8, ::)"
    | Loopback -> "is a loopback address, which inside a guest is the guest itself"
    | Link_local -> "is link-local, reachable only over the host's own link"
    | Multicast -> "is a multicast address"
  ;;

  let microvm_dns_env = "MASC_KEEPER_MICROVM_DNS"
  let microvm_dns_toml_key = "sandbox.microvm_dns"

  (* What the workspace named, apart from anything the host supplies. Blank is
     unset. A value that is set and is not a usable address is refused. *)
  let microvm_dns_configured raw =
    match String.trim raw with
    | "" -> Ok None
    | value ->
      (match nameserver_of_string value with
       | Ok address -> Ok (Some address)
       | Error refusal ->
         Error (Printf.sprintf "%S %s" value (nameserver_refusal_to_string refusal)))
  ;;

  (* The same rule for a reader, whose refusal names the setting. *)
  let configured_nameserver raw =
    microvm_dns_configured raw
    |> Result.map_error (fun detail -> microvm_dns_toml_key ^ "=" ^ detail)
  ;;

  let host_nameserver_for_guest = function
    | None ->
      Error
        (Printf.sprintf
           "the host has no nameserver in /etc/resolv.conf for a guest to copy; set %s \
            in runtime.toml to the resolver a guest should use. A running server reads \
            it when it next starts"
           microvm_dns_toml_key)
    | Some text ->
      nameserver_of_string text
      |> Result.map_error (fun refusal ->
        Printf.sprintf
          "the host's resolver %s %s; set %s in runtime.toml to a resolver a guest can \
           reach. A running server reads it when it next starts"
          text
          (nameserver_refusal_to_string refusal)
          microvm_dns_toml_key)
  ;;

  let microvm_dns_from ~configured ~host =
    match configured_nameserver configured with
    | Error _ as refused -> refused
    | Ok (Some address) -> Ok address
    | Ok None -> host_nameserver_for_guest host
  ;;

  let microvm_dns_effective_from ~configured ~host =
    match configured_nameserver configured with
    | Error detail -> Error detail
    | Ok (Some address) -> Ok (Some address)
    | Ok None -> Ok (Result.to_option (host_nameserver_for_guest host))
  ;;

  let microvm_dns_host_problem_from ~configured ~host =
    match configured_nameserver configured with
    | Error _ | Ok (Some _) -> None
    | Ok None ->
      (match host_nameserver_for_guest host with
       | Ok _ -> None
       | Error detail -> Some detail)
  ;;

  let microvm_dns () =
    microvm_dns_from
      ~configured:(get_string ~default:"" microvm_dns_env)
      ~host:(host_nameserver ())
  ;;

  let microvm_dns_effective () =
    microvm_dns_effective_from
      ~configured:(get_string ~default:"" microvm_dns_env)
      ~host:(host_nameserver ())
  ;;

  let microvm_dns_host_problem () =
    microvm_dns_host_problem_from
      ~configured:(get_string ~default:"" microvm_dns_env)
      ~host:(host_nameserver ())
  ;;

  (* What a guest boots with when neither the keeper nor the workspace names a
     size is under these keys in the runtime.toml this build carries. *)
  let microvm_memory_key = "MASC_KEEPER_MICROVM_MEMORY"
  let microvm_memory_toml_key = "sandbox.microvm_memory"
  let microvm_cpus_key = "MASC_KEEPER_MICROVM_CPUS"
  let microvm_cpus_toml_key = "sandbox.microvm_cpus"

  (* The workspace size is read from the boot override store, where the
     [sandbox] table of runtime.toml leaves it, and never from the process
     environment. [masc restart] gives the server the environment of the shell
     that ran it, so a variable read here let that shell, not the file, decide
     the size of every guest. The keys keep their old names only because the
     store is keyed by them.

     Blank is unset, as it is for [get_int]. A value that is set and does not
     parse is refused rather than read as the default: the operator asked for
     a size, and booting on another one would say nothing. *)
  let guest_dimension_configured parse raw =
    if String.equal (String.trim raw) ""
    then Ok None
    else Result.map Option.some (parse raw)
  ;;

  let microvm_memory_configured =
    guest_dimension_configured Keeper_microvm_guest_size.memory_of_string
  ;;

  (* A reader's refusal names the runtime.toml key. The build's value is
     looked up only when the workspace sets none. *)
  let configured_guest_dimension ~key ~toml_key ~default parse =
    let configured =
      match Config_boot_overrides.get_opt key with
      | Some raw -> guest_dimension_configured parse raw
      | None -> Ok None
    in
    (match configured with
     | Ok (Some dimension) -> Ok dimension
     | Ok None -> parse (default ())
     | Error _ as refused -> refused)
    |> Result.map_error (fun detail -> toml_key ^ ": " ^ detail)
  ;;

  let microvm_memory () =
    configured_guest_dimension
      ~key:microvm_memory_key
      ~toml_key:microvm_memory_toml_key
      ~default:(fun () -> Shipped_runtime_toml.string microvm_memory_toml_key)
      Keeper_microvm_guest_size.memory_of_string
  ;;

  let microvm_cpus () =
    let configured =
      match Config_boot_overrides.get_typed_opt microvm_cpus_key with
      | None -> Ok None
      | Some (Config_boot_overrides.Int n) ->
        Result.map Option.some (Keeper_microvm_guest_size.cpus_of_int n)
      | Some (Config_boot_overrides.String raw) ->
        guest_dimension_configured Keeper_microvm_guest_size.cpus_of_string raw
      | Some ((Config_boot_overrides.Bool _ | Config_boot_overrides.Float _) as v) ->
        Error
          (Printf.sprintf
             "expected integer cpus; got %S"
             (Config_boot_overrides.typed_value_to_string v))
    in
    (match configured with
     | Ok (Some dimension) -> Ok dimension
     | Ok None ->
       Keeper_microvm_guest_size.cpus_of_int (Shipped_runtime_toml.int microvm_cpus_toml_key)
     | Error _ as refused -> refused)
    |> Result.map_error (fun detail -> microvm_cpus_toml_key ^ ": " ^ detail)
  ;;

  let firecracker_worker_memory_key = "MASC_FIRECRACKER_WORKER_MEMORY"
  let firecracker_worker_memory_toml_key = "sandbox.firecracker_worker_memory"

  (* LINUX_MIB in scripts/firecracker/workspace-linux.py. Two guests split
     the rest, and neither boots with less than 512 MiB. *)
  let firecracker_worker_linux_mib = 1024
  let min_firecracker_worker_memory_mib = firecracker_worker_linux_mib + (2 * 512)

  let firecracker_worker_memory_of_string raw =
    match Keeper_microvm_guest_size.memory_of_string raw with
    | Ok memory
      when Keeper_microvm_guest_size.memory_mib memory < min_firecracker_worker_memory_mib ->
      Error
        (Printf.sprintf
           "%S is too small; the Linux worker needs %dm or more"
           raw
           min_firecracker_worker_memory_mib)
    | (Ok _ | Error _) as read -> read
  ;;

  let firecracker_worker_memory_configured =
    guest_dimension_configured firecracker_worker_memory_of_string
  ;;

  let firecracker_worker_memory_default () =
    firecracker_worker_memory_of_string
      (Shipped_runtime_toml.string firecracker_worker_memory_toml_key)
  ;;

  let firecracker_worker_memory () =
    configured_guest_dimension
      ~key:firecracker_worker_memory_key
      ~toml_key:firecracker_worker_memory_toml_key
      ~default:(fun () -> Shipped_runtime_toml.string firecracker_worker_memory_toml_key)
      firecracker_worker_memory_of_string
  ;;

  let microvm_guest_size ~memory ~cpus =
    Keeper_microvm_guest_size.resolve
      ~memory
      ~cpus
      ~default_memory:microvm_memory
      ~default_cpus:microvm_cpus
  ;;

  let microvm_work_volume_size_env = "MASC_KEEPER_MICROVM_WORK_VOLUME_SIZE"
  let microvm_work_volume_size_toml_key = "sandbox.microvm_work_volume_size"

  let microvm_work_volume_size () =
    get_string
      ~default:(Shipped_runtime_toml.string microvm_work_volume_size_toml_key)
      microvm_work_volume_size_env
  ;;

  let microvm_build_volume_size_env = "MASC_KEEPER_MICROVM_BUILD_VOLUME_SIZE"
  let microvm_build_volume_size_toml_key = "sandbox.microvm_build_volume_size"

  let microvm_build_volume_size () =
    get_string
      ~default:(Shipped_runtime_toml.string microvm_build_volume_size_toml_key)
      microvm_build_volume_size_env
  ;;

  let docker_playground_container_root_env = "MASC_KEEPER_DOCKER_PLAYGROUND_ROOT"
  let docker_playground_container_root_toml_key = "sandbox.docker_playground_root"

  (** @category Sandbox
      @ops_class operator *)
  let docker_playground_container_root () =
    get_string
      ~default:(Shipped_runtime_toml.string docker_playground_container_root_toml_key)
      docker_playground_container_root_env
end

(* --------------------------------------------------------------- *)
(* Preflight                                                       *)
(* --------------------------------------------------------------- *)

module Preflight = struct
  let enabled_env = "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED"
  let enabled_toml_key = "sandbox.preflight_enabled"

  let enabled () =
    get_bool ~default:(Shipped_runtime_toml.bool enabled_toml_key) enabled_env

  let ssh_ttl_sec_env = "MASC_KEEPER_SSH_PREFLIGHT_TTL_SEC"
  let ssh_ttl_sec_toml_key = "sandbox.ssh_preflight_ttl_sec"

  let ssh_ttl_sec () =
    max 0 (get_int ~default:(Shipped_runtime_toml.int ssh_ttl_sec_toml_key) ssh_ttl_sec_env)

  let ssh_read_ttl_sec_env = "MASC_KEEPER_SSH_PREFLIGHT_READ_TTL_SEC"
  let ssh_read_ttl_sec_toml_key = "sandbox.ssh_preflight_read_ttl_sec"

  let ssh_read_ttl_sec () =
    max 0
      (get_int ~default:(Shipped_runtime_toml.int ssh_read_ttl_sec_toml_key) ssh_read_ttl_sec_env)

  let ssh_disk_free_min_kib_env = "MASC_KEEPER_SSH_PREFLIGHT_DISK_FREE_MIN_KIB"
  let ssh_disk_free_min_kib_toml_key = "sandbox.ssh_preflight_disk_free_min_kib"

  let ssh_disk_free_min_kib () =
    max 0
      (get_int
         ~default:(Shipped_runtime_toml.int ssh_disk_free_min_kib_toml_key)
         ssh_disk_free_min_kib_env)
end

(* --------------------------------------------------------------- *)
(* Shell_timeout — typed-bucket SSOT                               *)
(* --------------------------------------------------------------- *)

module Shell_timeout = struct
  type bucket =
    | Io
    | Read
    | Cleanup_rm

  let global_default_sec = 30.0

  let bucket_key = function
    | Io -> "io"
    | Read -> "read"
    | Cleanup_rm -> "cleanup_rm"

  let bucket_default_sec = function
    | Io -> 30.0
    | Read -> 15.0
    | Cleanup_rm -> 10.0

  let per_bucket_env_var ~bucket =
    Printf.sprintf "MASC_KEEPER_SHELL_TIMEOUT_%s_SEC"
      (String.uppercase_ascii (bucket_key bucket))

  (** Empty-string env vars (used by test clearing patterns) must NOT
      be treated as "set". *)
  let trimmed_value_opt name =
    match raw_value_opt name with
    | Some v ->
      let t = String.trim v in
      if t = "" then None else Some t
    | None -> None

  let timeout_sec ~bucket () =
    let per_bucket_env = per_bucket_env_var ~bucket in
    match trimmed_value_opt per_bucket_env with
    | Some v ->
      Safe_ops.float_of_string_with_default
        ~default:global_default_sec v
    | None -> bucket_default_sec bucket
end
