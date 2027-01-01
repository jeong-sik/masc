(** The two files that make a station visible. Hold the configuration
    directory lock from capture through commit when writing. *)

val installed_text : string -> (string option, string) result
(** A bounded, owner-controlled UTF-8 file, or [None] for absence. *)

type t

val capture :
  declaration:string -> patch:string -> old_declaration:string option -> old_patch:string option ->
  (t, string) result
(** Match the exact inputs to the planner and retain their file identities.
    [None] means that the corresponding path was absent. *)

val commit : t -> next_declaration:string -> next_patch:string option -> (unit, string) result
(** Recheck after preparation and immediately before each rename. An absent
    patch may stay absent. If the declaration cannot be published, restore
    only a patch still owned by this write. A parent sync failure after the
    declaration rename leaves the new pair visible and is reported as such. *)
