module Backend = Keeper_microvm_backend

(** What each runtime is told about the network.

    A closed network is an isolation property, so it is spelled per runtime
    rather than in one grammar handed to all three. [container] and
    [nerdctl] take Docker's [--network none] / [--dns]. [msb] takes neither:
    [msb run --network none] answers "unexpected argument '--network' found"
    and [--dns] the same (0.6.16, 2026-09-04). Its own spellings are
    [--no-net] ("Disable all network access by default... without rules, the
    guest has no network reachability"), [--net <PROFILE>], and
    [--dns-nameserver <ADDR>].

    [Network_inherit] is a refusal for [msb]: leaving the flags off would
    hand the guest whatever msb's unstated default network is, and that is
    the difference between a keeper that reaches GitHub and one that reaches
    the host. What msb's default is has not been measured, so it is not
    assumed. [--no-net] answers [Network_none] and that is the only mode this
    module can say in msb's grammar today.

    Below is what was measured for Apple's runtime.

    [Network_none] closes it with [--network none].

    [Network_inherit] uses container's default network, which is a NAT
    ([container network inspect default] reports mode "nat"). A guest on it
    gets an address and a default route and reaches the outside: measured
    2026-08-28 on container 1.3.0, ping 8.8.8.8 answered in 39 ms, and with
    a nameserver supplied, HTTPS to api.github.com and `git ls-remote`
    against this repository both succeeded.

    The nameserver has to be supplied. The guest's /etc/resolv.conf points at
    the gateway, and the gateway does not answer DNS from inside the guest
    ("connection refused") even though the same port answers from the host.
    Without [--dns] the guest routes fine and resolves nothing, which reads
    as "no network" -- it is what made an earlier version of this module
    refuse [inherit] outright, on a claim that was wrong.

    [--network host] is a separate matter and still has no equivalent:
    container has no host network, and asking for one fails with "network
    host not found". [inherit] therefore means container's NAT, not the
    host's namespace, and the two differ in what the guest can reach on
    localhost. *)
let closed_network_args = [ "--network"; "none" ]

let nameserver_args dns =
  match dns with
  | Some server when String.trim server <> "" -> [ "--dns"; String.trim server ]
  | Some _ | None -> []
;;

(* A policy guest has one route out, and it is this proxy. A boot that does
   not know the listener would produce a guest that reaches nothing and cannot
   say why, so it is refused instead. *)
let policy_proxy_unknown =
  "microvm_policy_proxy_unknown: network_mode = \"policy\" needs this keeper's \
   egress proxy, and the lane has not reported one. The proxy is forked with \
   the keeper lane; a guest booting before it binds is refused rather than \
   started with no route."
;;

let apple_network_args ~dns ~policy_environment (network : Keeper_microvm_boot_plan.network) =
  match network, policy_environment with
  | Keeper_microvm_boot_plan.Network_none, _ -> Ok closed_network_args
  | Keeper_microvm_boot_plan.Network_inherit, _ -> Ok (nameserver_args dns)
  | Keeper_microvm_boot_plan.Network_policy _, [] -> Error policy_proxy_unknown
  | Keeper_microvm_boot_plan.Network_policy { socket }, (_ :: _ as environment) ->
    (* The guest has no network card and no resolver. The mounted socket is the
       enforcement: a subprocess that opens its own connection finds no route.
       A host-only network stood here, and on it a guest reached every host
       service listening on all interfaces without passing the proxy (measured
       2026-12-30 on container 1.6.1).

       The proxy speaks CONNECT, so the guest hands it a name and the proxy
       resolves it after the allowlist has judged that same name. One resolver,
       downstream of the matcher, leaves no second parser to disagree with the
       first.

       The proxy variables are how a client finds the one route. They are
       convenience: a client that ignores them finds no route rather than a way
       around. *)
    Ok
      (closed_network_args
       @ [ "-v"; socket ^ ":" ^ Exec_ssh_protocol.Relay.policy_socket_path ^ ":ro" ]
       @ List.concat_map (fun (name, value) -> [ "-e"; name ^ "=" ^ value ]) environment)
;;

let network_args_for
      backend
      ~dns
      (mode : Keeper_types_profile_sandbox.network_mode)
  =
  match (backend : Backend.container) with
  | Backend.Apple_container ->
    (match mode with
     | Keeper_types_profile_sandbox.Network_none -> Ok closed_network_args
     | Keeper_types_profile_sandbox.Network_inherit -> Ok (nameserver_args dns)
     (* An Apple policy guest boots from its plan, which names the listener. *)
     | Keeper_types_profile_sandbox.Network_policy -> Error policy_proxy_unknown)
  | Backend.Nerdctl_kata ->
    (match mode with
     | Keeper_types_profile_sandbox.Network_none -> Ok closed_network_args
     | Keeper_types_profile_sandbox.Network_inherit -> Ok (nameserver_args dns)
     | Keeper_types_profile_sandbox.Network_policy ->
       Error
         "microvm_network_mode_unmeasured: nerdctl can create an internal \
          network, so the shape is plausible, but whether a Kata guest on one \
          can still reach a public address by raw TCP has not been measured \
          (RFC-0415). A mode that is policy on one backend and advice on \
          another is worse than one that refuses. Next: measure it, then \
          replace this arm.")
  | Backend.Microsandbox ->
    (match mode with
     | Keeper_types_profile_sandbox.Network_none -> Ok [ "--no-net" ]
     | Keeper_types_profile_sandbox.Network_policy ->
       Error
         "microvm_network_mode_unmeasured: msb spells its own network policy \
          (--no-net / --net <PROFILE>), and which profile leaves only a host \
          listener reachable has not been measured (RFC-0415). msb also does \
          not boot under masc today -- its list output carries no labels -- \
          so this arm has no live path to measure on yet."
     | Keeper_types_profile_sandbox.Network_inherit ->
       Error
         "microvm_network_mode_unexpressible: msb 0.6.16 rejects --network \
          and --dns and spells its own policy --no-net / --net <PROFILE> / \
          --dns-nameserver. --no-net answers network_mode = \"none\", but \
          what msb's network is with no flag at all has not been measured, \
          so network_mode = \"inherit\" is not handed to it as an omission. \
          Next: set network_mode = \"none\" on this Keeper, or measure msb's \
          default network and name the profile that matches inherit.")
;;
