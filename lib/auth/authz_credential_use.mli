(* An observation and no authority: no decision reads this
   module. A credential that it does not know works as well as one that it
   does. *)

(** When each credential last worked, and from which program (RFC
    a-person-sees-and-ends-where-they-are-signed-in, 2.4).

    {!Authz_zone} holds one table beside its state. The two doors of the
    server write to it, the one that every HTTP request passes and the stdio
    one, and the lists of sign-ins and tokens read it.

    It is not part of the authorization log. A line for each request would grow
    the log with the traffic, and a value that may be lost does not belong in a
    file that must lose none. The server keeps the table in a file of its own
    and writes it now and then ({!Server_credential_use}), so a crash loses the
    last minutes of it.

    A table may be read and written from any domain. *)

type credential =
  | Session of Authz_types.Session_id.t
  | Pat of Authz_types.Pat_id.t
  | Service_credential of Authz_types.Service_credential_id.t
  | Player_credential of Authz_types.Player_credential_id.t

type use =
  { at_ms : int
  ; client : string option
        (** The program, as the request named it. [None] for a request that named
            none. *)
  }

type t

(** An empty table that nobody records in yet. *)
val create : unit -> t

(** Says that every use from [now_ms] on is recorded. A table that was
    {!restore}d goes on from the time it already has. *)
val start : t -> now_ms:int -> unit

(** The time since which every use is recorded, or [None] before {!start}. A
    credential that {!find} does not know has not worked since then, and may
    have worked before. The one exception is a process that was killed: the uses
    since its last write are gone, and this time stays. *)
val since_ms : t -> int option

(** The credential worked now. The use before it is forgotten. *)
val note : t -> credential -> use -> unit

val find : t -> credential -> use option

(** Forgets every credential that no list shows at [now_ms] by the records of the
    state. A person's own list keeps the PATs that ended
    ({!Login_pat_routes.list}), and after a leak the last use of one is what
    they look for: a PAT is forgotten when its person is deleted. A credential
    of another kind is forgotten when it does not act, and so is one that the
    log does not know. *)
val forget_unlisted : t -> Authz_state.t -> now_ms:int -> unit

(** The table as the text of its file. Two tables that hold the same have the
    same text. *)
val to_string : t -> string

(** Puts the table that {!to_string} wrote in place of what this one holds.
    [Error] says why the text is not such a table, and changes nothing. *)
val restore : t -> string -> (unit, string) result
