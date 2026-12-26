(** The dates of mail, which web servers and news feeds write too. *)

val read : string -> int option
(** The whole second of [Fri, 25 Dec 2026 09:44:55 +0900]. The zone is [GMT] or
    an offset. [-0000] says that nobody knows the zone, and is refused. *)

val read_universal : string -> int option
(** {!read}, but [-0000] is UTC, as RFC 5322 has it. Many feeds of podcasts
    write their dates so. *)
