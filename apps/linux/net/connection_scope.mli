(** Whom the app is connected as: the server's address and the principal
    its credential belongs to ([GET api/v1/auth/whoami]). A chat, its
    draft and the saved records of its messages belong to one scope. So
    another server, or another account's credential on the same server,
    starts with none of them, and a new token or a new session of the same
    account goes on where the last one stopped, as a sign-in after a
    refusal does (RFC-native-keeper-chat-clients D3). *)

type t

val make : server:Uri.t -> Whoami_t.principal -> t

val equal : t -> t -> bool

val key : t -> string
(** The BLAKE2b-256 hex of the scope written one way: the scheme, the
    host in lower case, the port with the scheme's own filled in, the base
    path without a trailing [/], and the principal. Two ways of writing
    one address get one key. It names a folder and shows no account. *)
