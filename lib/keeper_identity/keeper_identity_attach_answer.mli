(** The server's answer to a request to attach a Keeper to a declared provider
    ([POST /api/v1/keepers/<keeper>/oauth-login]).

    The server writes it with {!to_json} and [masc identity attach] reads it
    with {!of_json}, so a field that changes here changes for both. The
    dashboard and the TUI decode the same JSON with their own code; the
    field names are pinned by a test so a rename cannot pass unnoticed.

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

(** Which client the sign-in names to the provider. *)
type sign_in_client =
  | Client_document
      (** masc's published Client ID Metadata Document: the provider reads
          the client from masc's public URL. A provider that cannot read it
          stops on its own page and never sends the browser back, so only
          the operator sees the refusal. *)
  | Registered_as of string
      (** masc registered itself with the provider under this name for this
          sign-in. *)
  | Operator_app  (** The app the operator filed for this account. *)

type t =
  | Attached of { subject : subject; tool_count : int; message : string }
      (** The catalog is written, with this many tools. *)
  | Sign_in_at of
      { subject : subject
      ; authorize_url : string
      ; attempt_id : string
      ; expires_in_sec : float
      ; client : sign_in_client
      }
      (** Open [authorize_url] within [expires_in_sec]; the attachment is
          written when the provider sends the browser back to masc. *)

val to_json : t -> Yojson.Safe.t

val of_json : Yojson.Safe.t -> (t, string) result
(** Reads what {!to_json} writes. A value that lacks a field {!to_json}
    writes, holds it as another JSON type, or carries both shapes' fields is
    an [Error] naming the first field that did not read. Members {!to_json}
    does not write are ignored, so a server one field ahead still reads. *)

val lines : t -> string list
(** [key: value] lines for a terminal. *)
