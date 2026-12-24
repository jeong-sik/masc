(** What a Lane worker needs of the [lane.toml] built into it. *)

type t = {
  revision : string;  (** The version it answers [initialize] with. *)
  max_reply_bytes : int;  (** The largest line the host reads from it. *)
}

val read : string -> (t, string) result
(** Of the text of [lane.toml]. A missing or blank revision and a missing or
    non-positive [resources.max_reply_bytes] are refused. *)
