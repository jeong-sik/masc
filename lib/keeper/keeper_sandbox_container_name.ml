type t = string

type spec =
  | Micro_vm_persistent of
      { keeper_name : string
      ; network_mode : Keeper_types_profile_sandbox.network_mode
      ; base_path : string
      }
  | Micro_vm_work_volume_trim of { keeper_name : string }
  | Micro_vm_volume_repair of { keeper_name : string }
      (** The keeper name has passed work-volume segment validation. Preserve
          its case and original helper spelling while bounding long names. *)
  | Micro_vm_volume_claim of { keeper_name : string }
      (** The claims helper of the same spelling family: one helper name per
          keeper name is what serializes claim writes across workspaces. *)
  | Micro_vm_volume_copy of
      { keeper_name : string
      ; base_path : string
      }
  | Docker_persistent of
      { keeper_name : string
      ; network_mode : Keeper_types_profile_sandbox.network_mode
      ; base_path : string
      ; launch : Keeper_sandbox_docker_launch.t
      ; user_identity_dir : string
      }

type docker_launch =
  | Docker_read of { keeper_name : string }
  | Docker_managed of
      { keeper_name : string
      ; network_mode : Keeper_types_profile_sandbox.network_mode
      }

(* apple/container [ManagedContainer.nameValid], unchanged from 1.3.1 to
   1.4.1: at most 63 characters (the DNS label length) and
   [^[a-zA-Z0-9][a-zA-Z0-9_.-]+$]. The other microVM runtimes are looser --
   msb 0.6.16 takes 128 bytes of the same characters and nerdctl, like
   Docker, bounds no length -- so a guest name Apple accepts is accepted by
   all three, and the name does not have to know which one boots it.

   The character rule needs no check here. Every segment is either a fixed
   prefix starting with a letter, [Workspace_utils.safe_filename] output
   ([a-z0-9._-], anything else escaped as [_xx]), a network mode word, an
   integer or lowercase hex. A trim keeper segment has already passed the
   work-volume validator, which accepts the same ASCII set and preserves case. *)
let micro_vm_guest_max_length = 63

(* The base-path segment names the MASC instance, not a secret; eight hex
   characters is what both keeper-lifetime names have always carried. *)
let base_path_hash_segment_length = 8

(* The digest that stands in for the cut part of a guest name. Two guests
   collide only when their names keep the same prefix, mode, base-path hash
   and first keeper characters and their full names agree on these 64 bits.
   The names that coexist on one host are keepers x modes x base paths --
   hundreds -- so the birthday bound is far below one in a billion. A cut
   name cannot equal a name that was not cut, either: the uncut one has a
   separator nine characters from its end, where a cut one has digest hex. *)
let cut_name_digest_hex_length = 16

let separator = "-"

let base_path_segment base_path =
  String.sub
    (Keeper_sandbox_runtime_setup.base_path_hash base_path)
    0
    base_path_hash_segment_length
;;

let spell ~prefix ~keeper_segment ~qualifiers =
  String.concat separator (prefix :: keeper_segment :: qualifiers)
;;

(* A full name longer than [limit] keeps everything but the keeper segment,
   which is cut to the room left once the digest is appended. The cut name
   is exactly [limit] long.

   The room is never negative for the specs this module bounds. A persistent
   guest's fixed part is at most 49 characters, leaving at least 14 for the
   keeper. A trim helper's prefix, suffix, separators and digest use 39,
   leaving 24 keeper characters. *)
let fit ~limit ~prefix ~keeper_segment ~qualifiers =
  let full = spell ~prefix ~keeper_segment ~qualifiers in
  if String.length full <= limit
  then full
  else (
    let digest =
      String.sub
        (Agent_core_sha256.hex full)
        0
        cut_name_digest_hex_length
    in
    let qualifiers = qualifiers @ [ digest ] in
    let room = limit - String.length (spell ~prefix ~keeper_segment:"" ~qualifiers) in
    spell ~prefix ~keeper_segment:(String.sub keeper_segment 0 room) ~qualifiers)
;;

let make spec =
  match spec with
  | Micro_vm_persistent { keeper_name; network_mode; base_path } ->
    fit
      ~limit:micro_vm_guest_max_length
      ~prefix:"masc-keeper-vm"
      ~keeper_segment:(Workspace_utils.safe_filename keeper_name)
      ~qualifiers:
        [ Keeper_types_profile_sandbox.network_mode_to_string network_mode
        ; base_path_segment base_path
        ]
  | Micro_vm_work_volume_trim { keeper_name } ->
    (* Existing helpers use [masc-keeper-work-<keeper>-trim]. Keep every
       already-valid spelling so cleanup after an upgrade still finds it.
       Overlong names could never be created by Apple. Their digest differs
       from an uncut name's final [trim], which contains non-hex characters. *)
    fit
      ~limit:micro_vm_guest_max_length
      ~prefix:"masc-keeper-work"
      ~keeper_segment:keeper_name
      ~qualifiers:[ "trim" ]
  | Micro_vm_volume_repair { keeper_name } ->
    fit
      ~limit:micro_vm_guest_max_length
      ~prefix:"masc-keeper-work"
      ~keeper_segment:keeper_name
      ~qualifiers:[ "repair" ]
  | Micro_vm_volume_claim { keeper_name } ->
    fit
      ~limit:micro_vm_guest_max_length
      ~prefix:"masc-keeper-work"
      ~keeper_segment:keeper_name
      ~qualifiers:[ "claims" ]
  | Micro_vm_volume_copy { keeper_name; base_path } ->
    fit
      ~limit:micro_vm_guest_max_length
      ~prefix:"masc-keeper-copy"
      ~keeper_segment:keeper_name
      ~qualifiers:[ base_path_segment base_path ]
  | Docker_persistent { keeper_name; network_mode; base_path; launch; user_identity_dir } ->
    let key = Keeper_sandbox_docker_launch.configuration_key launch in
    (* The Docker network and not the mode: a container keeps the network it
       was created on, so one that an earlier version put on another network
       under the same mode must have another name. *)
    let network =
      match Keeper_sandbox_runtime_setup.docker_network_args network_mode with
      | Ok ((_ : string list), network) -> network
      (* A refused mode starts no container. The mode still tells the name
         apart from the others. *)
      | Error (_ : string) -> Keeper_types_profile_sandbox.network_mode_to_string network_mode
    in
    (* A container also keeps the mounts it was created with. One that shared
       another part of [.masc] must have another name. *)
    let shared_state =
      List.map
        (fun (_, _, path) -> path)
        Keeper_sandbox_runtime_setup.docker_workspace_state_mounts
    in
    spell
      ~prefix:"masc-keeper-docker"
      ~keeper_segment:(Workspace_utils.safe_filename keeper_name)
      ~qualifiers:
        [ network
        ; base_path_segment base_path
        ; Agent_core_sha256.hex (String.concat "\000" (key :: user_identity_dir :: shared_state))
        ]
;;

(* Docker reserves a name even for --rm while the command runs. The PID
   separates processes, but reads in one process can start in the same
   millisecond. Allocate their sequence here, just as for managed starts. *)
let launch_sequence = Atomic.make 0

let fresh_docker ~started_at launch =
  let identity =
    [ string_of_int (Unix.getpid ())
    ; string_of_int (int_of_float (started_at *. 1000.))
    ; string_of_int (Atomic.fetch_and_add launch_sequence 1)
    ]
  in
  match launch with
  | Docker_read { keeper_name } ->
    spell
      ~prefix:"masc-keeper-read"
      ~keeper_segment:(Workspace_utils.safe_filename keeper_name)
      ~qualifiers:identity
  | Docker_managed { keeper_name; network_mode } ->
    spell
      ~prefix:"masc-keeper-managed"
      ~keeper_segment:(Workspace_utils.safe_filename keeper_name)
      ~qualifiers:(Keeper_types_profile_sandbox.network_mode_to_string network_mode :: identity)
;;

let to_string name = name
