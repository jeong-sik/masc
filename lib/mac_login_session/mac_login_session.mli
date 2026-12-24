(** Whether this process runs inside a Mac login that is still open.

    macOS ties a process to the login it was started in. A server that keeps
    running after its user logs out stays tied to the login that ended: it and
    the clients it starts no longer reach the keychain, so an official client
    whose sign-in is kept there reports that it is not signed in. A login the
    user opens later does not change that. Only a server started in the new
    login reads the keychain again. *)

type standing =
  | Inside
  | Outside
      (** No open login holds this process: the one it was started in ended,
          or it was started outside of one, over ssh for example. *)
  | Not_mac

val standing : unit -> standing
(** Asks macOS each time; nothing is kept. *)
