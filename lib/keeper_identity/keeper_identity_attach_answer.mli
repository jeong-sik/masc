(** The server's answer to a request to attach a Keeper to a declared provider
    ([POST /api/v1/keepers/<keeper>/oauth-login]).

    This module is the one definition of that answer: the server writes it
    with {!to_json} and [masc identity attach] reads it with {!of_json}, so a
    field that changes changes for both.

    A provider that needs a browser sign-in answers with the URL to open, and
    nothing is attached until the provider sends the browser back. Any other
    provider is attached by the request itself: the server lists its tools
    and writes the catalog before it answers. *)

type subject =
  { keeper : string
  ; provider : string  (** Declaration id. *)
  ; account : Keeper_oauth_account.t
  ; provider_label : string
  }

type t =
  | Attached of { subject : subject; tool_count : int; message : string }
      (** The catalog is written, with this many tools. *)
  | Sign_in_at of
      { subject : subject
      ; authorize_url : string
      ; attempt_id : string
      ; expires_in_sec : float
      ; registration_client_name : string option
            (** Present when masc registered itself with the provider under
                this name for this sign-in. *)
      }
      (** Open [authorize_url] within [expires_in_sec]; the attachment is
          written when the provider sends the browser back to masc. *)

val to_json : t -> Yojson.Safe.t

val of_json : Yojson.Safe.t -> (t, string) result
(** Reads what {!to_json} writes. Any other value is an [Error] that names
    the first field that did not read. *)

val lines : t -> string list
(** [key: value] lines for a terminal. *)
