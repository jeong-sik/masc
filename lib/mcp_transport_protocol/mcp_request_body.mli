(** The body of one MCP request, decoded once.

    A route decodes the text it received here and hands this value on. The
    header checks, the session checks, the stream choice and the dispatcher
    all read the same decoded value; each used to decode the text again. *)

type t =
  | Json of Yojson.Safe.t
  | Malformed of string
      (** The text is not JSON. The string is what the parser raised, as
          [Printexc.to_string] writes it. *)

val parse : string -> t
(** Decodes [text]. A text of at least {!Safe_ops.json_parse_offload_min_bytes}
    is decoded on the worker pool, so the calling fiber may suspend. *)

val json : t -> Yojson.Safe.t option

val field : string -> t -> Yojson.Safe.t option
(** [field key body] is the first [key] of a body that is a JSON object. A
    missing key, another JSON value and a malformed body are [None]. *)
