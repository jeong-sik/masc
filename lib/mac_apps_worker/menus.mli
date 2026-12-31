(** Menus and their items, by their titles. Nothing opens on the screen to read
    them. *)

open Mac_apps.Mac_port

type 'element entry = private {
  element : 'element;
  title : string;
  enabled : bool;
  marked : bool;  (** With a check mark. *)
  shortcut : string option;  (** As {!Keys.read} takes it. *)
  opens : 'element option;  (** Another menu. *)
}

val line : _ entry -> string

module Make (Mac : S) : sig
  val bar : Mac.element -> (Mac.element, string) result
  (** The menu bar of an app. *)

  val menu_of : Mac.element -> Mac.element option
  (** The menu that hangs at an element. A pop up button has one while it is open. *)

  val entries_at : Mac.element -> above:string -> string list -> (Mac.element entry list, string) result
  (** What the menu at the end of a path of titles has. [above] is what a refusal
      calls the menu that the path begins in. *)

  val find : Mac.element -> above:string -> string list -> (Mac.element entry, string) result
  (** The enabled item that a path of titles leads to. *)

  val with_shortcut : Mac.element -> Keys.t -> (string list * Mac.element entry) option
  (** The enabled item that shows this shortcut, however deep in the menu, and the
      path to it. *)
end
