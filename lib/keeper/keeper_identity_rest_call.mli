(** What a call of the REST tool says, and whether it is admitted
    (docs/rfc/RFC-a-keeper-reads-a-services-rest-api-with-a-key-of-its-own.md,
    sections 2.2 and 2.3).

    The call names a service, one of its reads and the read's arguments.
    The arguments are read strictly, so the model learns the shape from a
    refusal and not from a request sent with another meaning.

    It is admitted when it is made, on checks that are all decided before
    any request is sent:

    - the service is declared and has a [rest] table;
    - the switch store reads, and an operator has not switched the service
      off for this Keeper ({!Keeper_identity_switch});
    - the read is declared and the arguments fit
      ({!Keeper_rest_address}).

    A listing passes the first two and needs neither a key nor a read. This
    reads declarations and the switch store, and no secret. It sends
    nothing.

    The design's fourth check, the key, is not made here. It is made where
    the request is sent ({!Keeper_identity_rest}), after these and once the
    read has a way to the service, so that a secret is read only when a
    request is about to be sent. An entry of the Keeper's own is read on
    every runtime, because it is the Keeper's own. An entry of the shared
    scope is read only when the commands of this Keeper's runtime receive
    it ({!Keeper_identity_rest_key}). *)

type admitted =
  | Listing of Keeper_rest_surface.t
      (** The [rest] table whose reads are to be listed. *)
  | Reading of { rest : Keeper_rest_surface.t; read : Keeper_rest_surface.read; url : string }
      (** A read to send: the table its header comes from, the read as it is
          declared, and the address built from the arguments. *)

val admit :
  base_path:string -> keeper_name:string -> Yojson.Safe.t -> (admitted, string) result
(** [admit ~base_path ~keeper_name args] is what the call may do, or the
    words that refuse it. The words say which check failed and, for a
    service, which services can be read; for an argument, which ones the
    read takes. *)
