(** The key a route signs with, decoded for its protocol by the rule the
    masc server applies to the key it stores for the binding
    ([Lane_webhook_grant.decode_key]). A key the server would refuse is
    refused here, and an accepted key is the same bytes the server checks
    with, so what the bridge signs verifies.

    The Python bridge used the text it was given (the hub stripped white
    space from both ends first) and decoded only [standard_v1]. Here:
    - [masc_v1]: the text as given, not empty.
    - [standard_v1]: [whsec_] and canonical padded base64 of 24 to 64
      bytes, after one final newline is dropped; the key is those bytes.
      Python's [base64.b64decode(..., validate=True)] gives the same bytes
      for every such key, and also took a key of any length and
      non-canonical padding bits, which the server refuses.
    - [bearer_v1] and [cloudevents_v1]: one final newline dropped, then
      visible ASCII only and not empty; the key is the token.
    - The other HMAC protocols: one final newline dropped, not empty.

    "One final newline" is [\r\n], [\n] or [\r], as
    [Keeper_secret_projection.strip_one_final_newline] drops it. Key bytes
    need not be UTF-8: the server reads them from a file as they are. *)

type t

val of_string : Signal_protocol.t -> string -> (t, string) result

val protocol : t -> Signal_protocol.t
val key : t -> string
(** The HMAC key, or for [bearer_v1] and [cloudevents_v1] the token. *)
