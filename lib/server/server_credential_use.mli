(* What a person reads about their own sign-ins and tokens
   comes from here, and nothing here lets a request in or keeps one out. *)

(** Records when each credential last worked, and keeps the record over a
    restart (RFC a-person-sees-and-ends-where-they-are-signed-in, 2.4).

    The record is {!Authz_zone.uses}. It is written to
    [<base path>/.masc/auth/credential-use.json], mode [0600]. *)

(** Records the credential of [request] when it works. A request whose
    credential is wrong or ended, and a request of a session that the check of
    its origin or CSRF token refuses, record nothing. A request that is refused
    later, because its credential does not reach that far, did use it.

    {!Server_account_table} calls this for every HTTP request. It reads memory
    only. *)
val note : zone:Authz_zone.t -> now_ms:(unit -> int) -> Httpun.Request.t -> unit

(** Puts what the file of [base_path] holds in {!Authz_zone.uses}. A base path
    with no such file changes nothing. [Error] says why the file was not
    read, and changes nothing. *)
val restore : base_path:string -> Authz_zone.t -> (unit, string) result

(** {!restore}s the record, says from when it is complete, and forks on [sw] the
    fiber that writes it every five minutes when it changed. The shutdown hooks
    write it once more. A file that is not read or not written is said in the
    server log and stops nothing: the record is not needed to decide
    anything. *)
val start
  :  sw:Eio.Switch.t
  -> clock:_ Eio.Time.clock
  -> base_path:string
  -> now_ms:(unit -> int)
  -> Authz_zone.t
  -> unit
