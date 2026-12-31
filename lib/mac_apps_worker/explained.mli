(** What a run stands for, for whoever approves it. They have not seen the lists
    and pictures that its numbers come from. *)

open Mac_apps.Mac_port

module Make (Mac : S) : sig
  val run :
    Desk.Make(Mac).t -> window option -> Steps.t list -> Yojson.Safe.t ->
    (Lane_addon_call_context.explained, string) result
  (** These are the arguments of a run with those steps in this window, or in the
      one that it opens. They come back with the app of the window beside its
      number, beside the number of an element what the Keeper has read of it, and
      beside a place what was there when the Keeper last got places in the window.
      A place in a window that the run goes on to is as it was. Refused with an
      element that the Keeper has not read of. *)
end
