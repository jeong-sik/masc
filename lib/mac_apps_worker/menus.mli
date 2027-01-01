(** Menus and their items, by their titles. Nothing opens on the screen to read
    them. *)

open Mac_apps.Mac_port

type 'element entry = private {
  element : 'element;
  title : string;
  enabled : bool option;  (** [None] when the app did not say. *)
  marked : bool;  (** With a check mark. *)
  shortcut : string option;  (** As {!Keys.read} takes it. *)
  opens : 'element option;  (** Another menu. *)
}

val line : _ entry -> string

module Make (Mac : S) : sig
  val bar : Mac.element -> (Mac.element, string) result
  (** The menu bar of an app. *)

  val menu_of : Mac.element -> (Mac.element option, string) result
  (** The menu that hangs at an element. Only [Ok None] says to open one. *)

  val entries_at : Mac.element -> above:string -> string list -> (Mac.element entry list, string) result
  (** What the menu at the end of a path of titles has. [above] is what a refusal
      calls the menu that the path begins in. *)

  val find : Mac.element -> above:string -> string list -> (Mac.element entry, string) result
  (** The unique enabled item that a path of enabled titles leads to. Prefer
      the exact title and accept a spelling variant only if unambiguous. *)

  val with_shortcut : Mac.element -> Keys.t -> (string list * Mac.element entry) option
  (** The one enabled item showing this shortcut and its path. Incomplete
      readings and ambiguous shortcuts cannot stand in for a key press. *)
end
