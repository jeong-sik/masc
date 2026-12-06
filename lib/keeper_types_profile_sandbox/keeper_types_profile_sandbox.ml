type sandbox_profile = Keeper_sandbox_config.sandbox_profile =
  | Docker
    (** Containerized execution with hardened defaults: cap-drop,
        no-new-privs, read-only rootfs, tmpfs, pids/memory limits.
        Network defaults to [Network_none]. *)
  | Micro_vm
    (** One lightweight virtual machine per container, through Apple's
        [container] CLI on macOS 26+. The guest runs its own Linux kernel,
        so an escape has to cross the hypervisor rather than a shared
        kernel. Measured 2026-08-28 on an M3 Max: about 460 MB of host
        memory per running guest, a 1.3-2.4s boot paid once per keeper
        (#31340 adopts the guest across turns), and 0.06-0.10s per call
        after that. Network defaults to [Network_none]. *)
  | Remote_ssh
    (** Execution on a remote host over SSH (Phase 1 lane,
        docs/superpowers/specs/2026-08-27-openssh-microvm-exec-design.md
        {e 4.2}). Transport-only: the Docker container knobs are not
        reproduced, [network_mode = "none"] is rejected at config load
        ([remote_ssh_no_network_mode]), and the only accepted network
        mode is [Network_inherit] (the default). Execute and read dispatch
        run over the SSH runner; the Docker-shaped arms refuse this profile
        rather than falling back to a host route. *)

module Laws = Keeper_sandbox_profile_laws

let profile_to_laws = function
  | Docker -> Laws.Prof_docker
  | Micro_vm -> Laws.Prof_micro_vm
  | Remote_ssh -> Laws.Prof_remote_ssh
;;

let profile_of_laws = function
  | Laws.Prof_docker -> Docker
  | Laws.Prof_micro_vm -> Micro_vm
  | Laws.Prof_remote_ssh -> Remote_ssh
;;

module Sandbox_profile_tla = struct
  type t = sandbox_profile =
    | Docker
    | Micro_vm
    | Remote_ssh

  let to_tla_symbol = function
    | Docker -> "Docker"
    | Micro_vm -> "Micro_vm"
    | Remote_ssh -> "Remote_ssh"
  ;;

  let all_states = List.map profile_of_laws Laws.all_sandbox_profiles
  let all_symbols = List.map to_tla_symbol all_states
  let terminal_symbols = []
  let active_symbols = []
  let idle_symbols = []

  let is_terminal = function
    | Docker | Micro_vm | Remote_ssh -> false
  ;;

  let is_active = function
    | Docker | Micro_vm | Remote_ssh -> false
  ;;

  let is_idle = function
    | Docker | Micro_vm | Remote_ssh -> false
  ;;
end
(** Dispatch symbols for {!sandbox_profile}. Kept in a submodule so the
    [to_tla_symbol] / [all_symbols] / [all_states] names cannot be shadowed
    by the [network_mode] helpers below. Matches the 3-variant
    [sandbox_profile] domain in
    [proofs/sandbox_profile/SandboxProfileLaws.v]. *)

type network_mode =
  | Network_none
  | Network_inherit
  | Network_policy
      (** Outbound traffic reaches a proxy the MASC server owns and nothing
          else, and the proxy judges each destination against the keeper's
          allowlist.

          The enforcement point is the backend's own network boundary, not an
          environment variable: [HTTPS_PROXY] is advice, and a subprocess
          carrying its own socket ignores advice. Measured 2026-09-04 on
          Apple [container] 1.3.1, a guest on an [--internal] network cannot
          reach 1.1.1.1:443 or a public address by raw TCP, and can reach a
          listener on the host gateway. *)

let network_mode_to_laws = function
  | Network_none -> Laws.Net_none
  | Network_inherit -> Laws.Net_inherit
  | Network_policy -> Laws.Net_policy
;;

let network_mode_of_laws = function
  | Laws.Net_none -> Network_none
  | Laws.Net_inherit -> Network_inherit
  | Laws.Net_policy -> Network_policy
;;

let to_tla_symbol = function
  | Network_none -> "Network_none"
  | Network_inherit -> "Network_inherit"
  | Network_policy -> "Network_policy"
;;

let all_states = List.map network_mode_of_laws Laws.all_network_modes
let all_symbols = List.map to_tla_symbol all_states
let terminal_symbols = []
let active_symbols = []
let idle_symbols = []

let is_terminal = function
  | Network_none | Network_inherit | Network_policy -> false
;;

let is_active = function
  | Network_none | Network_inherit | Network_policy -> false
;;

let is_idle = function
  | Network_none | Network_inherit | Network_policy -> false
;;

let sandbox_profile_to_string = Keeper_sandbox_config.sandbox_profile_to_string

(** Parse a sandbox profile string. Canonical values are ["docker"],
    ["microvm"] and ["remote_ssh"]. *)
let sandbox_profile_of_string = Keeper_sandbox_config.sandbox_profile_of_string

(* Issue #8467: Variant SSOT — sourced from Rocq-proved
   [Keeper_sandbox_profile_laws.all_sandbox_profiles]; adding a constructor to
   [sandbox_profile] forces [profile_to_laws] and [sandbox_profile_to_string]
   exhaustiveness. *)
let all_sandbox_profiles = Sandbox_profile_tla.all_states
let valid_sandbox_profile_strings = Keeper_sandbox_config.valid_sandbox_profile_strings

let network_mode_to_string = function
  | Network_none -> "none"
  | Network_inherit -> "inherit"
  | Network_policy -> "policy"
;;

let network_mode_of_string raw =
  match String.trim (String.lowercase_ascii raw) with
  | "none" -> Some Network_none
  | "inherit" -> Some Network_inherit
  | "policy" -> Some Network_policy
  | _ -> None
;;

(* Issue #8467: Variant SSOT for [network_mode], sourced from Rocq laws. *)
let all_network_modes = all_states
let valid_network_mode_strings = List.map network_mode_to_string all_network_modes

let default_network_mode_for_profile profile =
  Laws.default_network_mode_for_profile (profile_to_laws profile)
  |> network_mode_of_laws
;;

(* ── the box ─────────────────────────────────────────────────────────── *)

type observation_run =
  | Observe
  | Guest_local

let observation_run_to_laws = function
  | Observe -> Laws.Obs_observe
  | Guest_local -> Laws.Obs_guest_local
;;

let observation_run_of_laws = function
  | Laws.Obs_observe -> Observe
  | Laws.Obs_guest_local -> Guest_local
;;

let observation_run_to_string = function
  | Observe -> "observe"
  | Guest_local -> "guest_local"
;;

let observation_run_of_string raw =
  match String.trim (String.lowercase_ascii raw) with
  | "observe" -> Some Observe
  | "guest_local" -> Some Guest_local
  | _ -> None
;;

let all_observation_runs = List.map observation_run_of_laws Laws.all_observation_runs
let valid_observation_run_strings = List.map observation_run_to_string all_observation_runs
let default_observation_run = observation_run_of_laws Laws.default_observation_run

let obs_rejection_message = function
  | Laws.Rej_docker_no_observation_run ->
    "docker_no_observation_run: sandbox_profile \"docker\" runs no \
     masc-exec-shim, so there is no box to choose; remove observation_run \
     or move the keeper to \"microvm\" or \"remote_ssh\""
;;

(* Delegated to Rocq-proved [Keeper_sandbox_profile_laws.observation_run_rejection]. *)
let observation_run_rejection profile run =
  match
    Laws.observation_run_rejection
      (profile_to_laws profile)
      (observation_run_to_laws run)
  with
  | None -> None
  | Some reason -> Some (obs_rejection_message reason)
;;

let net_rejection_message = function
  | Laws.Rej_remote_ssh_no_network_none ->
    "remote_ssh_no_network_mode: sandbox_profile \"remote_ssh\" does \
     not support network_mode = \"none\" (only \"inherit\" is \
     accepted in Phase 1; per-VM egress policy arrives with the \
     microVM backend)"
  | Laws.Rej_remote_ssh_no_network_policy ->
    "remote_ssh_no_network_mode: sandbox_profile \"remote_ssh\" does not \
     support network_mode = \"policy\" (an endpoint's network is its host's \
     policy, not something masc sets; only \"inherit\" is accepted)"
  | Laws.Rej_docker_no_network_policy ->
    "docker_no_network_policy: sandbox_profile \"docker\" does not support \
     network_mode = \"policy\" because the Docker egress boundary is \
     unmeasured (RFC-0415). Use \"microvm\" for a policy lane, or \"none\" / \
     \"inherit\" here."
;;

(* Delegated to Rocq-proved [Keeper_sandbox_profile_laws.network_mode_rejection]. *)
let network_mode_rejection profile mode =
  match
    Laws.network_mode_rejection
      (profile_to_laws profile)
      (network_mode_to_laws mode)
  with
  | None -> None
  | Some reason -> Some (net_rejection_message reason)
;;

(* The observation-only gate fast path ({!Keeper_gate_readonly}) keys on this
   predicate, delegated to [Keeper_sandbox_profile_laws.runs_in_disposable_guest]. *)
let runs_in_disposable_guest profile =
  Laws.runs_in_disposable_guest (profile_to_laws profile)
;;

let backend_unimplemented_message profile =
  Printf.sprintf
    "sandbox_profile=%s has no runtime in this build; the call is refused \
     rather than dispatched to another backend"
    (sandbox_profile_to_string profile)
;;

type tree_location =
  | Shared_mount
  | Endpoint_owned

let tree_location_to_laws = function
  | Shared_mount -> Laws.Loc_shared_mount
  | Endpoint_owned -> Laws.Loc_endpoint_owned
;;

let tree_location_of_laws = function
  | Laws.Loc_shared_mount -> Shared_mount
  | Laws.Loc_endpoint_owned -> Endpoint_owned
;;

(* A microvm guest's tree is on the named work volume: the host
   never mounts the playground into it, so every consumer that branches on
   the location reaches that tree through the remote lane. *)
let tree_location_of_profile profile =
  Laws.tree_location_of_profile (profile_to_laws profile) |> tree_location_of_laws
;;

(* Verify once at module load that every OCaml <-> Laws adapter is a true
   two-way bijection and that dispatch symbols are unique across every
   [sandbox_profile] and [network_mode] constructor. *)
let () =
  assert (
    List.length (List.sort_uniq String.compare Sandbox_profile_tla.all_symbols)
    = List.length all_sandbox_profiles);
  assert (
    List.length (List.sort_uniq String.compare all_symbols)
    = List.length all_network_modes);
  List.iter
    (fun p -> assert (profile_of_laws (profile_to_laws p) = p))
    all_sandbox_profiles;
  List.iter
    (fun lp -> assert (profile_to_laws (profile_of_laws lp) = lp))
    Laws.all_sandbox_profiles;
  List.iter
    (fun m -> assert (network_mode_of_laws (network_mode_to_laws m) = m))
    all_network_modes;
  List.iter
    (fun lm -> assert (network_mode_to_laws (network_mode_of_laws lm) = lm))
    Laws.all_network_modes;
  List.iter
    (fun r -> assert (observation_run_of_laws (observation_run_to_laws r) = r))
    all_observation_runs;
  List.iter
    (fun lr -> assert (observation_run_to_laws (observation_run_of_laws lr) = lr))
    Laws.all_observation_runs;
  List.iter
    (fun loc -> assert (tree_location_of_laws (tree_location_to_laws loc) = loc))
    [ Shared_mount; Endpoint_owned ];
  List.iter
    (fun lloc -> assert (tree_location_to_laws (tree_location_of_laws lloc) = lloc))
    [ Laws.Loc_shared_mount; Laws.Loc_endpoint_owned ]
;;
