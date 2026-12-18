(** What the server answers when an operator asks it to attach a Keeper to a
    declared provider ([POST /api/v1/keepers/<keeper>/oauth-login]).

    The server answers in one of two shapes. A provider that needs a browser
    sign-in answers with the URL to open, and nothing is attached until the
    provider sends the browser back. Any other provider is attached by the
    request itself: the server lists its tools and writes the catalog before
    it answers. *)

type t =
  | Attached of { provider_label : string; tool_count : int }
      (** The catalog is written, with this many tools. *)
  | Sign_in_at of { provider_label : string; authorize_url : string; expires_in_sec : float }
      (** Open [authorize_url] within [expires_in_sec]; the attachment is
          written when the provider sends the browser back to masc. *)

val of_json : Yojson.Safe.t -> (t, string) result
(** An answer with [authorize_url] and no [attached] is [Sign_in_at]; one with
    [attached: true], a [tool_count] and no [authorize_url] is [Attached].
    Both shapes need [provider_label]. Any other answer is an [Error] that
    names what was missing, so a changed answer is reported, not guessed. *)

val lines : t -> string list
(** [key: value] lines for a terminal. *)
