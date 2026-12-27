(** Physical roles in the filesystem key store. *)
type role = Payload | Lease | Staging | Sidecar | Fence

val classify : string -> role
(** An ordinary key ending in [.lock] names an update sidecar. In the
    lease namespace that suffix may be part of a real lease name.
    The config patch lock and names ending in [.fence] are private
    coordination files in that namespace. *)

val lease_prefix : string
val lease : string -> string
val fence_suffix : string
val staging_suffix : string
val reserved_component : string -> bool
val component_error : string -> string option
(** A physical name must represent exactly one supported key component. *)

val staging_leaf : string -> slot:int -> string
(** No key component can begin like a stage, so a stage never has the name
    of a value, also on a volume that folds case. *)

val relative_path : string -> string
(** Convert a validated logical key into its relative storage path. *)

val directory_sensitive : string -> bool
(** Whether the name can change role at the lease directory boundary. *)

type directory
val directory : root:string -> string -> directory
(** Resolve one directory's relationship to the lease namespace.
    Call from a blocking worker. *)

val entry : directory -> string -> role
(** Classify a single member of a previously observed directory. *)

val lease_entry : at_root:bool -> string -> role
(** Classify one physical name in the lease root or a nested group. *)

val classify_native : root:string -> string -> role
(** Classify a resolved native path. Resolve the current lease directory
    for this operation, including when that directory is itself a link.
    Call from a blocking worker. *)
