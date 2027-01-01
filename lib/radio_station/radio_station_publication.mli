(** Preparing the radio package and checking an upgrade, before any file
    is written. All inputs are TOML text or values for the new manifest. *)

val same : Otoml.t -> Otoml.t -> bool
(** Compare every field and its type. Table keys may be written in any
    order, while array items must stay in order. *)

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
    order of the connections. A refusal describes both distinct plans
    when there is no record of the operator's return-line choice. *)

val follow :
  declaration:string -> previous:string -> planned:string -> steer:bool -> (string, string) result
(** Return the changes from the installed webhooks to [planned] only when
    the installed webhooks still match the previous package's entire plan.
    An empty result means no webhook would change. On refusal, [steer]
    names the recorded choice to keep when publishing by hand. *)

val guest_additions :
  declaration:string -> planned:string -> permitted:string list -> (unit, string) result
(** A guest-only edit can add just those webhooks allocated to the named
    guests. Keep every existing webhook with its ordering and permissions. *)
