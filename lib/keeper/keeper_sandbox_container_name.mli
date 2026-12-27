(** The name every keeper sandbox container is created under.

    A container runtime refuses a name that breaks its rules, and it refuses
    at the boot, so a name built outside those rules is a keeper that cannot
    start -- on every turn, for the same reason. Use {!make} to find the
    same guest or helper again and {!fresh_docker} for independent runs. *)

type t = private string

(** What the container is for, which fixes the runtime it reaches and the
    coordinates the name has to tell apart. *)
type spec =
  | Micro_vm_persistent of
      { keeper_name : string
      ; network_mode : Keeper_types_profile_sandbox.network_mode
      ; base_path : string
      }
      (** The keeper-lifetime guest. Stable: every process of the keeper
          computes the same name, so adopting a running guest is a probe. *)
  | Micro_vm_work_volume_trim of { keeper_name : string }
      (** The keeper name has passed work-volume segment validation. Preserve
          its case and original helper spelling while bounding long names. *)
  | Micro_vm_volume_repair of { keeper_name : string }
      (** The one-shot helper that runs [e2fsck] on a Keeper's image-backed
          volume. Stable, so a
          repair finds and removes one a dead server left behind. *)
  | Micro_vm_volume_claim of { keeper_name : string }
      (** The one-shot helper that reads and writes the work volume's claims
          marker. Stable across workspaces: the shared name is what
          serializes two workspaces' claim writes against each other. *)
  | Micro_vm_volume_copy of
      { keeper_name : string
      ; base_path : string
      }
      (** The helper that copies a work volume. Its name has the workspace in
          it, so one in another workspace does not stop this one. *)
  | Docker_persistent of
      { keeper_name : string
      ; network_mode : Keeper_types_profile_sandbox.network_mode
      ; base_path : string
      ; image : string
      ; user_identity_dir : string
            (** The host folder of the account files that the container mounts. *)
      }
      (** The keeper-lifetime Docker container. Stable like the guest, and
          also split by the resolved image reference and by the folder of the
          mounted account files: one digest over both ends the name. *)

type docker_launch =
  | Docker_read of { keeper_name : string }
      (** A one-shot Docker container for one read. Unique per run. *)
  | Docker_managed of
      { keeper_name : string
      ; network_mode : Keeper_types_profile_sandbox.network_mode
      }
      (** A Docker container started through sandbox control rather than by a
          turn. Unique per run. *)

val make : spec -> t
(** Deterministic: the same [spec] always gives the same name.

    Docker bounds no name length, so a Docker spec is spelled in full. A
    microVM guest must fit every runtime the profile can select; the
    tightest is Apple's [container] at 63 characters. A guest name that
    fits is spelled in full; one that does not keeps its prefix, network
    mode and base-path hash (or the trim suffix), cuts the keeper segment,
    and ends in a digest of the full name, so two keepers that share the kept
    part of their names still get two guests. *)

val fresh_docker : started_at:float -> docker_launch -> t
(** Allocate a name per launch, including when two calls in one process
    supply the same wall time [started_at] in seconds. *)

val to_string : t -> string
