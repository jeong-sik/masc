(** What an operator can tick when settings move to another server
    (RFC a-servers-settings-move-in-one-file-and-arrive-switched-off, 2).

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

val selected_by_default : t -> bool
(** Whether the box starts ticked. Off for what can open an approval, for the
    repository list, whose rows mostly name folders of the machine it was
    written on, for presets, which are saved copies and not the settings in
    force, and for everything of {!After_keepers_start}. *)

type round =
  | First
  | After_keepers_start
      (** A row that has no switch and names a Keeper. It is taken only when
          that Keeper is registered on the receiving server, so an operator
          starts the Keepers and sends the same file again. *)

val round : t -> round

val compare : t -> t -> int
(** The order of {!all}. *)
