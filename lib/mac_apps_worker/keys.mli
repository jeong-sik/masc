(** The keys that a step can press, by the names of a key event on the web. *)

open Mac_apps.Mac_port

type t = {
  code : int;  (** Which key of an American keyboard. *)
  text : string;
      (** What it writes. Empty for a key that writes nothing, and where macOS has to say what it writes. *)
  modifiers : modifier list;
  elsewhere : (string * modifier list) list;
      (** On another keyboard it is the first key that writes one of these, held down with these. Empty for a key that is
          in the same place on every keyboard. *)
}

val read : string -> (t, string) result
(** Such as [Enter], [a], [Meta+s] or [Shift+Tab], in any case. With Command or
    Control a capital letter is the letter itself, as a menu shows it. *)

val examples : string

val modifiers : (string * modifier) list
(** The names that a click may hold down. *)

val typed : string -> t
(** The key that types one letter of a text, in any script. *)

val same : t -> t -> bool
(** The same key with the same ones held down. *)

val backspace : t

val line_break : t
(** In a text of several lines. Where people chat, the Enter key alone sends the
    message. *)

val command : int
(** The code of the Command key itself. *)
