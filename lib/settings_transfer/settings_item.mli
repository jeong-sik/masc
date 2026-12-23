(** What an operator can tick when settings move to another server
    (RFC a-servers-settings-move-in-one-file-and-arrive-switched-off, 2).

    The type is closed: a new kind of setting is a new constructor, and every
    match below then names the place that has to decide about it. Secrets are
    not an item here: their values never enter the settings file. *)

type t =
  | Groups
  | Runtime
  | Prompt_overrides
  | Identity_overrides
  | Skills
  | Keepers
  | Patches
  | Lane_addons
  | Lane_subscriptions
  | Repositories
  | Candle_policy
  | Live_parameters
  | Presets
  | Approval_modes
  | Channel_bindings
  | Schedules

val all : t list
(** Every item once, in the order an import writes them: what is named comes
    before what names it. *)

val to_string : t -> string
(** The name in the file and on the wire. *)

val of_string : string -> t option

val selected_by_default : t -> bool
(** Whether the box starts ticked. Off for what can open an approval, answer
    on a channel or run at a time of its own, and for presets, which are saved
    copies and not the settings in force. *)

val compare : t -> t -> int
(** The order of {!all}. *)
