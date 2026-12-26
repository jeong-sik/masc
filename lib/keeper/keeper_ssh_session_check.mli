(** Whether an SSH endpoint takes the sessions that one connection has to carry
    (RFC an-ssh-connection-is-opened-once-and-used-again, §3.6). *)

type answer =
  | Enough
  | Only of int  (** It took this many, the connection's own among them. *)
  | Unanswered of string  (** Something else failed, so the number is not known. *)

val ask : Keeper_ssh_connection.t -> sessions:int -> answer
(** Has [sessions] sessions open at once on the connection, its own among them,
    and closes all but that one. Each runs a command that changes nothing on
    the endpoint. Nothing else may use the connection meanwhile. *)
