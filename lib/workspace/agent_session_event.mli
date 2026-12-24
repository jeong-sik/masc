(** What happened to an agent's session binding. *)

type t =
  | Session_bound
  | Session_rebound
  | Session_ended

val to_string : t -> string
(** The name in the audit log and in the drop counter's [event_kind] label. *)
