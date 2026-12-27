(** Bilingual UI copy with compile-time language separation.

    Screens and widgets hold [Say.t] values and resolve them with the active
    [lang] at render time, preventing English/Korean string leaks across modes. *)

type lang =
  | Lang_ko
  | Lang_en

type t = {
  ko : string;
  en : string;
}

val make : ko:string -> en:string -> t
val literal : string -> t
val resolve : lang -> t -> string
val map : (string -> string) -> t -> t
val concat : sep:string -> t list -> t

val lang_code : lang -> string
val lang_of_code : string -> lang option
(** Strict parser: returns [None] for any unknown language code. *)

val equal_lang : lang -> lang -> bool
val equal : t -> t -> bool

module Common : sig
  (** Shared bilingual UI terms synchronized with [SPEC.md] §7 and
      [dashboard/src/lib/copy.ts]. *)

  val working : t
  val loading : t
  val empty : t
  val no_data : t
  val retry : t
  val reload : t
  val apply : t
  val cancel : t
  val close : t
  val reset_default : t
  val removed : t
  val keys_summary : int -> t
  val items_summary : int -> t
end

module Keeper : sig
  val next_turn_words : t
  (** What an operator writes to a Keeper. Its next turn reads it, and only that turn. *)
end

module Settings : sig
  (** Bilingual UI copy for Settings focus filtering and Help search. *)

  val changed_and_active : t
  val all_incl_defaults : t
  val defaults_hidden : int -> t
  val header_focus_counts : visible:int -> total:int -> t
  val help_filter_placeholder : t
end
