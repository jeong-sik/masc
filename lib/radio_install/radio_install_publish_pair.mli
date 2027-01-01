(** The two files that make a station visible. Hold the configuration
    directory lock from capture through commit when writing. *)

val installed_text : string -> (string option, string) result
(** A bounded, owner-controlled UTF-8 file, or [None] for absence. *)

val pending : declaration:string -> (bool, string) result
val require_settled : declaration:string -> (unit, string) result
val recover : declaration:string -> patch:string -> (unit, string) result
(** Under the configuration lock, resolve an interrupted change before
    reading the inputs to a new plan. Leave unrelated edits alone. *)

type t

val capture :
  declaration:string -> patch:string -> old_declaration:string option -> old_patch:string option ->
  (t, string) result
(** Match the exact inputs to the planner and retain their file identities.
    [None] means that the corresponding path was absent. *)

val commit :
  observe:([ `Prepared | `Patch | `Declaration ] -> unit) ->
  t -> next_declaration:string -> next_patch:string option -> (unit, string) result
(** Recheck after preparation and immediately before each rename. An absent
    patch may stay absent. Record a two-file change before the first rename.
    Restoring the patch in this process and on restart uses the same rules.
    [observe] runs synchronously after each durable step. *)
