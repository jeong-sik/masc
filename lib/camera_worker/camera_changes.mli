(** Optional connection reports through the host's [masc_v1] webhook ingress.
    Each state change is posted, signed, to this installation's own binding,
    so a cable hears the change without polling. *)

type port

val port : key:string -> masc_port:int -> (port, string) result
(** [key] is [<...>/lane-webhooks/<installation>/<binding>/signing], an
    absolute path; the installation and binding are read from it. *)

val read_key : port -> (string, string) result
(** The signing key, read again on every send so a rotated key is used.
    The installation and binding folders must be real folders of this user
    that nobody else can write, and the key a single private file of 1 to
    4096 bytes. The folders are checked by path; the opened key must be the
    file that was checked, so a key swapped during the read is refused. *)

type delivery = { path : string; body : string; signature : string; event_id : string }

val delivery : port -> key:string -> Camera_preview.snapshot -> (delivery, string) result
(** The request for one state: the ingress path, the body
    [{"delivery_id", "payload": {"state", "revision"}}], its
    [X-MASC-Signature] value and the event id the host answers with. The
    same state always makes the same delivery, so a retry is a duplicate to
    the host. The epoch never leaves this computer. *)

val acknowledged : delivery -> status:int -> string -> bool
(** The host retained this delivery: [202] and
    [{"state": "retained" | "already_retained", "event_id": <ours>}]. *)

type signal
(** A change of the preview's state. The preview's [on_change] raises it. *)

val signal : unit -> signal
val notify : signal -> unit

val publish :
  clock:_ Eio.Time.clock -> net:_ Eio.Net.t -> port -> Camera_preview.t -> signal -> 'a
(** Keep posting the latest state until cancelled. A failed post is retried
    after 1 second, doubling up to 30. Between posts it waits for the next
    change; a request's deadline also ends the wait, so an expiry is posted
    when it happens. *)
