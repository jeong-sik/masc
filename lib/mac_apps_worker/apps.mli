(** Apps by the names that people give them, and how one is opened. *)

open Mac_apps.Mac_port

module Make (Mac : S) : sig
  val is_called : string -> window -> bool
  (** The app of this window has this name, bundle id or path. *)

  val path_of : string -> (string, string) result
  (** Of the app with this name, bundle id or path, which need not run. *)

  val running : string -> int option
  (** The pid of the app at this path, if it has a window. *)

  val launch :
    Clock.t -> path:string -> called:string -> file:string option -> started:(int -> unit) ->
    (window * Doubt.t option, string) result
  (** The window that comes up, or the one that shows the file, and what is to
      doubt about it. [started] gets the pid as soon as there is one. An app that is
      open already stays as it is. *)
end
