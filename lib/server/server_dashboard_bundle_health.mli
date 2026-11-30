(** The [dashboard_bundle] section of [/health?full=1] (#51730).

    The page that stands in for the dashboard discloses no reason, and its
    route is open to everyone, so a bundle that breaks after the start leaves
    the operator with only a 503. This section carries the failure kind and
    the words the boot log prints, so the reason is visible on the health
    payload instead. *)

(** The bundle file whose readability decides the console page. *)
val page : string

(** Why the bundle cannot give the dashboard page now, in words; [None] when
    it can. *)
val unreadable : unit -> string option

val to_yojson : unit -> Yojson.Safe.t
(** [status] is [ok] when the bundle can give the dashboard page, and
    [unavailable] with [operator_action_required], [reason_kind] and the
    reason otherwise. *)
