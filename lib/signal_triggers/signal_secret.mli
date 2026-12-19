(** The key a route signs with, read by the function the masc server reads
    the binding's stored key with ({!Webhook_protocol.decode_key}). A key
    the server would refuse is refused here, and an accepted key is the
    same bytes the server checks with, so what the bridge signs verifies.

    The Python bridge used the text it was given (the hub stripped white
    space from both ends first) and decoded only [standard_v1]:
    - [masc_v1] keeps its white space here.
    - The other protocols drop one final newline ([\r\n], [\n] or [\r])
      and keep the rest.
    - [standard_v1] takes canonical padded base64 of 24 to 64 bytes.
      Python's [base64.b64decode(..., validate=True)] gives the same bytes
      for every such key, and also took a key of any length and
      non-canonical padding bits, which the server refuses.
    - [bearer_v1] and [cloudevents_v1] take visible ASCII only.

    Key bytes need not be UTF-8: the server reads them from a file as they
    are. *)

type t

val of_string : Signal_protocol.t -> string -> (t, string) result

val protocol : t -> Signal_protocol.t
val key : t -> string
(** The HMAC key, or for [bearer_v1] and [cloudevents_v1] the token. *)
