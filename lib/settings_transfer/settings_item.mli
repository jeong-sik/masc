(** What an operator can tick when settings move to another server
    (RFC a-servers-settings-move-in-one-file, 2).

    The type is closed: a new kind of setting is a new constructor, and every
    match below then names the place that has to decide about it. Secrets are
    not an item here: their values never enter the settings file. *)

type t =
  | Identity_overrides
  | Groups
  | Runtime
  | Prompt_overrides
  | Skills
  | Keepers
  | Patches
  | Lane_addons
  | Candle_policy
  | Live_parameters
  | Repositories
  | Presets
  | Approval_modes
  | Lane_subscriptions
  | Channel_bindings
  | Schedules

val all : t list
(** Every item once, in the order an import writes them: what is named comes
    before what names it. *)

val to_string : t -> string
(** The name in the file and on the wire. *)

val of_string : string -> t option

val compare : t -> t -> int
(** The order of {!all}. *)
