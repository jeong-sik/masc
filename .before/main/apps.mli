(** Apps by the names that people give them, and how one is opened. *)

open Mac_apps.Mac_port

val between_glances : float
(** So often somebody has to see whether an app that opens has come up over theirs. *)

module Make (Mac : S) : sig
  val is_called : string -> window -> bool
  (** The app of this window has this name, bundle id or path. *)

  val path_of : string -> (string, string) result
  (** Of the app with this name, bundle id or path, which need not run. *)

  val running : string -> int option
  (** The pid of the app at this path, if it has a window. *)

  val opened :
    Clock.t -> path:string -> called:string -> file:string option -> started:(int -> unit) ->
    meanwhile:(unit -> unit) -> (window * Doubt.t option, string) result
  (** The window that the app has or that comes up, or the one that shows the file,
      and what is to doubt about it. When macOS has to start or open something for
      it, [started] gets the pid as soon as there is one, and [meanwhile] is done over
      and over until the window is there. A title that only contains
      a file name never confirms its identity. Equally likely windows
      without a document path do not identify a target. *)
end
