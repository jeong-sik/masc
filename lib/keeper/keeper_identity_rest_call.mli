(** What a call of the REST tool says, and whether it is admitted
    (docs/rfc/RFC-a-keeper-reads-a-services-rest-api-with-a-key-of-its-own.md,
    sections 2.2 and 2.3).

    The call names a service, one of its reads and the read's arguments.
    The arguments are read strictly, so the model learns the shape from a
    refusal and not from a request sent with another meaning.

    It is admitted when it is made, on four checks that are all decided
    before any request is sent:

    - the service is declared and has a [rest] table;
    - the switch store reads, and an operator has not switched the service
      off for this Keeper ({!Keeper_identity_switch});
    - for a read, this Keeper's commands receive the entry the declaration
      names as the key ({!Keeper_identity_rest_key});
    - the read is declared and the arguments fit
      ({!Keeper_rest_address}).

    A listing passes the first two and needs neither a key nor a read. This
    reads declarations, the switch store and, for a read, the Keeper's
    secrets. It sends nothing. *)

type admitted =
  | Listing of Keeper_rest_surface.t
      (** The [rest] table whose reads are to be listed. *)
  | Reading of { rest : Keeper_rest_surface.t; name : string; url : string; key : string }
      (** A read to send: the table its header comes from, the read's
          declared name, the address built from the arguments, and the key
          once read. The value that goes in the header is this one and no
          other. *)

val admit :
  base_path:string -> keeper_name:string -> Yojson.Safe.t -> (admitted, string) result
(** [admit ~base_path ~keeper_name args] is what the call may do, or the
    words that refuse it. The words say which check failed and, for a
    service, which services can be read; for a key, which entry to set and
    where; for an argument, which ones the read takes. *)
