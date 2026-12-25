(** The public base URL of a workspace, as a link is built on it. *)

type t = private
  { text : string  (** The address as written. A link is [text] and a path. *)
  ; origin : Http_origin.t
      (** The same address, as the authority of a request is compared with it. *)
  }

val parse : string -> (t, string) result
(** Read a plain [http://] or [https://] origin of printable ASCII with a
    host, an optional valid port, and no userinfo, path, query, or fragment.
    Spaces around the address and slashes at its end are dropped. The error
    says what is expected and does not repeat the text, which can hold a
    password. *)
