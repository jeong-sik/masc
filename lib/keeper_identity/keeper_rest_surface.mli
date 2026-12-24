(** The REST reads a service declaration offers, read from its optional
    [rest] table
    (docs/rfc/RFC-a-keeper-reads-a-services-rest-api-with-a-key-of-its-own.md,
    section 2.1).

    The table says where the service's API is, which entry of the Keeper's
    secrets holds the key for it, and which GET reads the service offers.
    Reading the table is all this module does. It sends no request and reads
    no secret.

    The key's value is never in the declaration. [token_env] names an entry
    of the Keeper's secrets, and nothing here looks that entry up. *)

type error =
  | Missing_field of string
  | Empty_field of string
  | Wrong_type of { field : string; expected : string }
  | Unknown_field of string
      (** Why the table could not be read. A field is named the way the
          operator sees it in the file: [rest.reads[0].params[1].in].
          {!Keeper_oauth_provider} turns each of these into the same error of
          the declaration when it reads the file. *)

type param_in =
  | Path
      (** The argument fills a [{name}] of the read's path. *)
  | Query
      (** The argument goes to the query string after the path. *)

type param = private {
  name : string;
      (** What the model writes as the argument's name. It has the shape of a
          read's name, {!read.name}. Unique inside its read. *)
  in_ : param_in;
  required : bool;
      (** A parameter is required unless the declaration says otherwise, a
          query parameter too. A path parameter is always required, and a
          declaration that makes one optional is refused. *)
  description : string;
      (** Empty when the declaration gives none or gives an empty one. *)
}

type read = private {
  name : string;
      (** A lowercase letter, then lowercase letters, digits and [_]. Unique
          among the reads. *)
  description : string;
      (** Says what the read returns, in a sentence a model reads to choose a
          read. A read cannot do without it. Never blank. *)
  path : string;
      (** Starts with one [/] and holds no [?], [#] or ASCII control character.
          Every brace of it opens a [{name}] or closes the one before it: none
          is left open, closed with none open, or opened inside a name. Each
          [{name}] in it is one parameter with {!in_} = {!Path}, and each path
          parameter is a [{name}] in it. *)
  params : param list;
      (** In declaration order. *)
  fields : string list option;
      (** The members of the service's JSON answer that are kept, by name and
          at every depth ({!Keeper_rest_answer.outcome_of}). One or more
          names, each once and none blank. [None] when the declaration names
          none: the whole answer is kept. *)
}

type t = private {
  base_url : string;
      (** An [https://] address with a host, written with letters, digits and
          [- _ . / :] only. It carries no user info, query or fragment. The
          HTTP client connects to the host the text names. [https://1.2.3.4.5/x]
          is refused, since the client would read the host as [1.2.3.4] and
          send the key there. A written port is one to five digits from 1 to
          65535; the client reads any other as no port or as part of the
          path. *)
  token_env : string;
      (** The name of an entry of the Keeper's secrets: an ASCII letter or [_],
          then ASCII letters, digits and [_]. The secret store writes an entry
          under this shape only, and a command line receives it as
          [NAME=value]. *)
  token_header : string;
      (** An HTTP field name: letters, digits and the token punctuation of
          RFC 9110. [Authorization] when the declaration names none. *)
  token_prefix : string;
      (** What precedes the key in the header. It holds no ASCII control
          character. [Bearer ], with its space, is the prefix of
          [Authorization], in any case, when the declaration gives none. Any
          other header has the empty prefix then. *)
  reads : read list;
      (** In declaration order, one or more. *)
}

val token_punctuation : string
(** The punctuation a token of RFC 9110 holds beside letters and digits. An
    HTTP field name is made of them, and so are the type and the subtype of
    a media type. *)

val parse : Otoml.t -> (t, error) result
(** [parse table] reads the value a declaration has under [rest]. A value
    that is not a table is refused. *)
