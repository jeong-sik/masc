(** Operator readback. No task text, credentials, private prompts,
    replies, model diagnostics or original routing data. *)

type enrollment = Unconfigured | Configured of int | Unbound of int | Unreadable

val inspect :
  directory:string -> keeper:string -> enrollment:enrollment ->
  before:int64 option -> limit:int -> (Yojson.Safe.t, Keeper_fork_store.error) result
(** Outstanding counts cover the entire Keeper, including previous
    lifetimes. Rows are newest admissions first. Use settlement sequence
    to order completed work. Configured capacity is the operator's intent,
    not evidence that a server or a particular provider is serving. *)
