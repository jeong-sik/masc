(** Menus and their items, by their titles. Nothing opens on the screen to read
    them. *)

open Mac_apps.Mac_port

type shortcut

type 'element entry = private {
  element : 'element;
  title : string;
  enabled : bool option;  (** [None] when the app did not say. *)
  marked : bool;  (** With a check mark. *)
  shortcut : shortcut;
  primary : 'element option;  (** The primary item of a dynamic group, if known. *)
  opens : 'element option;  (** Another menu. *)
}

val line : _ entry -> string

module Make (Mac : S) : sig
  val bar : Mac.element -> (Mac.element, string) result
  (** The menu bar of an app. *)

  val menu_of : Mac.element -> (Mac.element option, string) result
  (** The menu that hangs at an element. Only [Ok None] says to open one. *)

  val entries_at :
    Mac.element -> above:string -> string list -> (Mac.element entry list * string option, string) result
  (** What the menu at the end of a path of titles has. [above] is what a refusal
      calls the menu that the path begins in. The second value explains an
      incomplete reading. Only inspection can use the items in such a reading. *)

  val find : Mac.element -> above:string -> string list -> (Mac.element entry, string) result
  (** The unique enabled item that a path of enabled titles leads to. Prefer
      the exact title and accept a spelling variant only if unambiguous. *)

  val with_shortcut :
    ?wait_until:((unit -> bool) -> bool) ->
    Mac.element -> Keys.t -> ((string list * Mac.element entry) option, string) result
  (** The one enabled item showing this shortcut and its path. Incomplete
      readings and ambiguous shortcuts are errors. Only [Ok None] reports
      that the menu does not offer this shortcut. [wait_until] can poll
      the disabled item while the app updates it. Before using an item
      that became enabled, check the whole menu for conflicts again. *)
end
