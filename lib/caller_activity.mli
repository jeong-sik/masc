(** The agents that called a tool since this server started, and when each last
    did. Kept in memory only. *)

type t

val create : unit -> t

val touch : t -> agent_name:string -> unit
(** The agent called a tool now. *)

val to_yojson : t -> Yojson.Safe.t
(** One [{name, idle_seconds}] for each agent, by name. *)

val to_markdown : t -> string
