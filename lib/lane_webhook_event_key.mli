(** The payload fields by which a declared inbound webhook knows that two
    deliveries are one event, for a sender that gives no delivery ID.

    {v event_key = ["/orderId", "/status"] v}

    Each item is a JSON Pointer into the payload that [deliver_when] reads. A
    sender may well send equal bodies for different events, so masc never
    compares whole bodies: only the operator knows which fields tell its
    events apart, and says so here. *)
type t

val parse :
  protocol:Webhook_protocol.t -> deliver_when:Lane_webhook_condition.t -> Yojson.Safe.t ->
  (t, string) result
(** A nonempty list of JSON Pointers, none of them twice. Only
    [hmac_sha256_v1] and [bearer_v1] take one: the other protocols say where
    a sender names its delivery. A key without a field that [deliver_when]
    reads is an error. A delivery that does not meet the condition is kept and
    not handed on; under such a key, a later one that does meet it could have
    the same name and count as already received. *)

val to_json : t -> Yojson.Safe.t
(** The list {!parse} read, in declaration order. *)

val name : t -> Yojson.Safe.t -> string option
(** One name for all payloads with the same values in the declared fields. The
    order of the fields in the declaration does not change it. A value is an
    integer, or a string that is not blank. [None] when a field is missing or
    holds anything else, so that nothing is taken for a repeat by a guess.
    The name has a space in it. An ID that a sender gives has none
    ({!Lane_webhook_wire}), so the two are never equal. *)
