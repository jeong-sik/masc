(* One-time codes that sign a browser in as the local operator. *)

(** The table of the codes that [masc dashboard] hands a browser (RFC
    sign-in-after-rbac 3.1).

    A terminal that holds [local-operator.key] turns it into a code through
    [POST /api/v1/auth/local-login-links], and opens
    [/auth/local?page=<page>#<code>] ({!Dashboard_page.link_path}).
    The page sends the code to [POST /api/v1/auth/local-login], which takes it
    out of the table and signs the browser in. A code is good once, for
    {!lifetime_ms} after it was issued, and only while the key it was asked with
    is still the key of the workspace.

    The table keeps the SHA-256 of each code and of its key, never the two
    themselves, and only in memory: a restart empties it, and the person runs
    the command again. The table is shared by the domains of the server through
    one [Atomic]. *)

type t

val create : unit -> t

(** Two minutes: enough for a browser to open, short for a link left in its
    history. *)
val lifetime_ms : int

(** [issue t ~now_ms ~key code] keeps [code], asked with [key], until
    [now_ms + lifetime_ms], which it returns, and drops every code that expired
    by [now_ms]. *)
val issue : t -> now_ms:int -> key:string -> string -> int

type redeemed =
  | Redeemed  (** The code was in the table and had not expired. It is gone now. *)
  | Expired  (** The code was in the table and had expired. It is gone now. *)
  | Key_replaced
      (** The code was in the table, asked with another key than [key]. It is
          gone now. *)
  | Unknown  (** No such code: never issued, used already, or issued before a restart. *)

(** [redeem t ~now_ms ~key code] takes [code] out of the table. [key] is the key
    of the workspace now. A second call with the same code is [Unknown]. *)
val redeem : t -> now_ms:int -> key:string -> string -> redeemed
