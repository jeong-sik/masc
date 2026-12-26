(** What each browser action may be given, and the interaction that it says. *)

val names : string list
(** Every argument that some action takes, without the ones that say where and
    what to act: [tabId], [expectedUrl] and [action]. *)

val actions : string list
(** The actions that {!read} knows. *)

val read :
  action:string ->
  (string * Yojson.Safe.t) list ->
  (Browser_lane.interaction, string) result
(** An action that is not known is refused, and so is an argument that the
    action does not take. *)
