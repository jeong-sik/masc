(** How a field's value stands in the target's own file. A runtime field
    written in the workspace runtime.toml compares with the value this build's
    config/runtime.toml holds at the same key. A Keeper or group file has no
    shipped counterpart, so every value written there is unshipped. *)
type t =
  | Optional_unset
      (** An optional key the entity accepts. It holds no value and no default. *)
  | Inherited
      (** Not written in the target's file. A default, an environment value or
          the runtime file decides the value. *)
  | Written_as_shipped
      (** Written with the value this build's config/runtime.toml holds. *)
  | Written_unlike_shipped
      (** Written with another value than this build's config/runtime.toml
          holds at the same key. *)
  | Written_unshipped
      (** Written at a key this build ships no value for: a provider, model,
          lane or endpoint the workspace declares, or a Keeper or group file's
          own setting. *)

val all : t list
val to_string : t -> string

val of_string : string -> t option
(** [None] for a word {!to_string} does not write. *)
