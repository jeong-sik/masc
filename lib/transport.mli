(** Transport protocol names and the OpenAPI document of the REST surface. *)

(** Protocol type *)
type protocol =
  | JsonRpc
  | Rest
  | Sse

val protocol_to_string : protocol -> string

(** {1 REST API} *)

module Rest : sig
  type http_method = GET | POST

  val method_to_string : http_method -> string
  val generate_openapi_document :
    scheme:string -> host:string -> port:int -> unit -> Yojson.Safe.t
  (** The OpenAPI 3.1 document. [scheme] (["http"] or ["https"]), [host] and
      [port] make the ["servers"] URL its reader dials. All three name the
      listener the request came in on, and a wildcard host is folded to
      loopback. *)
end
