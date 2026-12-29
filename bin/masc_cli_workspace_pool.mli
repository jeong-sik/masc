(** Manage the local Linux worker separately from a native microVM backend. *)
type mode = Auto | Firecracker | Off | Status

val resume_installed : mgr:[> 'tag Eio.Process.mgr_ty ] Eio.Resource.t -> base_path:string -> unit
(** On server startup, bring back only an already installed Linux worker.
    No provisioning, configuration edit or inner guest boot. *)

val run : base_path:string -> port:int -> mode -> int
(** [Auto] respects disabled and independently configured pools. [Firecracker]
    requires an actual guest round trip. [Off] removes only the automatic
    choice, preserving keys, endpoints, Keeper declarations and disks.
    [Status] reports the declared default without waking a machine. *)
