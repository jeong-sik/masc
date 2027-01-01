(** The [dashboard_bundle] section of [/health?full=1] (#51730).

    The page that stands in for the dashboard discloses no reason, and its
    route is open to everyone, so a bundle that breaks after the start leaves
    the operator with only a 503. This section carries the failure kind and
    the words the boot log prints, so the reason is visible on the health
    payload instead. *)

(** The bundle file whose readability decides the console page. *)
val page : string

(** Why the bundle cannot give [file], in words. *)
val unreadable_reason : file:string -> Web_dashboard.asset_load_error -> string

(** {!unreadable_reason} of {!page} now; [None] when the bundle gives it. *)
val unreadable : unit -> string option

val to_yojson :
  (Web_dashboard.loaded_asset, Web_dashboard.asset_load_error) result ->
  Yojson.Safe.t
(** The section for one bundle read. [status] is [ok] when the read succeeded,
    and [unavailable] with [operator_action_required] and [reason_kind]
    otherwise. [reason_kind] is one of [not_manifested], [build_unavailable],
    [binding_invalid], [installed_invalid] or [exact_read_failed], and [null]
    when the read succeeded. [status_reasons] is always present and empty
    when the read succeeded. *)
