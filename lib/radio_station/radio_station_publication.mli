(** Preparing the radio package and checking an upgrade, before any file
    is written. All inputs are TOML text or values for the new manifest. *)

val manifest :
  source:string -> installation:string -> command:string list -> shared:string list -> outputs:string ->
  (string, string) result
(** Edit the existing root [id] and [command] of [source], leaving the
    surrounding text intact. Append the generated [world.outputs] tables
    and check the resulting document. Each [shared] webhook must name
    an existing output of the unmodified template. *)

val upgrade :
  declaration:string -> plain:string -> steered:string -> (bool, string) result
(** [Ok false] when the installed [webhooks] match [plain], [Ok true]
    when only [steered] matches. Compare every typed field and keep the
    order of the connections. A refusal explains the differences without
    granting a new connection or changing a guest's authority. *)

val guest_additions :
  declaration:string -> planned:string -> permitted:string list -> (unit, string) result
(** A guest-only edit can add just those webhooks allocated to the named
    guests. Keep every existing webhook with its ordering and permissions. *)
