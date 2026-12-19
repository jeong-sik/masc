(** The webhook package's two ports. The host holds the signing keys,
    retains signed input and makes the HTTP delivery a cable authorizes.
    The worker never turns its arguments into a destination or a credential:
    it reports that the host keeps the evidence, and a direct [send] fails
    before any effect. *)

val server : unit -> Addon_worker.server
