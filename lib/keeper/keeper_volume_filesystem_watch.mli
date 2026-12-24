(** The latest ext4 state the server read for each Keeper volume.

    The superblock is the authority. This is a process-local projection of
    the last read, kept so a Keeper status read shows the state without
    spawning the [container] CLI. A server start begins with no observation. *)

(** What a volume holds. The build volume is recreated on every fresh guest
    boot; the work volume keeps the Keeper's tree across boots. *)
type volume_kind =
  | Work
  | Build

type volume =
  { name : string
  ; kind : volume_kind
  }

type failure =
  | Volume_absent
      (** The host has no volume of this name, as before the Keeper's first
          guest boot. *)
  | Inspect_refused of string
      (** [container volume inspect] failed or printed no JSON. *)
  | Inspect_unparsed of Keeper_volume_filesystem.inspect_failure
  | Image_unreadable of
      { source : string
      ; failure : Keeper_volume_filesystem.read_failure
      }

type reading =
  { source : string  (** Host path of the image that was read. *)
  ; state : Keeper_volume_filesystem.state
  }

type observation =
  { volume : string
  ; observed_at : float
  ; result : (reading, failure) result
  }

val image_backed : Keeper_meta_contract.keeper_meta -> bool
(** Whether the Keeper's volumes are disk images with a superblock to read: a
    [Micro_vm] Keeper on [Apple_container]. Other profiles and backends keep
    their tree in host directories. [meta] must be effective: durable meta
    carries a placeholder [sandbox_profile]. *)

type selection =
  | Established of volume list
  | Not_established of
      { tried_at : float
      ; detail : string
      ; known : volume list
          (** The volumes last established, empty when there were none since the
              server started. *)
      }
      (** It could not be established which volumes the Keeper mounts, or its
          profile is invalid. *)

val known_volumes : selection -> volume list
(** The volumes last established. A listing that fails once does not make the
    server forget them, so damage already found stays in view. *)

val select :
  now:float ->
  probe:(volume_name:string -> Keeper_sandbox_microvm.volume_probe_outcome) ->
  base_path:string ->
  Keeper_meta_contract.keeper_meta ->
  selection option * selection
(** Which volumes the Keeper mounts, by the rule boot uses
    ({!Keeper_sandbox_microvm.resolve_apple_volume_names_with}), after the
    Keeper's TOML is overlaid on [meta]. The answer is kept as the latest and
    returned after the previous latest. A Keeper that is not {!image_backed}
    has no volumes. *)

val latest_selection : base_path:string -> keeper_name:string -> selection option

val selected_work_volume :
  base_path:string -> keeper_name:string -> (string, string) result
(** The work volume in the {!known_volumes} of {!latest_selection}, or why there
    is none to name. Spawns nothing. *)

val observe :
  now:float ->
  inspect:(volume:string -> (Yojson.Safe.t option, string) result) ->
  read_image:
    (path:string ->
     (Keeper_volume_filesystem.state, Keeper_volume_filesystem.read_failure) result) ->
  volume:string ->
  observation option * observation
(** Read the volume's image, record the read as the latest, and return the
    previous latest beside it. The image path from the last good read is
    reused; [inspect] runs for the first read and after a failed one, and
    answers [None] when the host has no such volume. *)

val latest : volume:string -> observation option

val source : observation -> string option
(** The image path the observation read or failed to read; [None] when the
    volume is absent or its inspect failed. *)

val observation_fields : observation -> (string * Yojson.Safe.t) list
(** [filesystem] holds the state read, with the state [absent] for a volume
    the host does not have. [observation_failed] holds the reason when the
    state is unknown. *)

val failure_to_string : failure -> string
