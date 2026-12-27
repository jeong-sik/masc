(** A webhook protocol of a Lane webhook connection and how its key is read,
    the address a sender posts to, and the name of the event it makes. *)

type t =
  | Masc_v1
  | Standard_v1
  | Github_v1
  | Stripe_v1
  | Slack_v1
  | Discord_v1
  | Linear_v1
  | Hmac_sha256_v1
  | Vercel_v1
  | Bearer_v1
  | Cloudevents_v1
  | Cloudevents_hmac_v1

val all : t list

val to_string : t -> string
(** The name a declaration writes, ["masc_v1"] for [Masc_v1]. *)

val of_string : string -> (t, string) result
(** The protocol {!to_string} names; ["unknown webhook protocol"] for any
    other text. *)

val decode_key : t -> string -> (string, string) result
(** The key a connection signs and checks with, read from the text its
    owner saved:
    - [masc_v1]: the text as it is, not empty.
    - [standard_v1]: after {!Secret_text.strip_one_final_newline},
      [whsec_] then canonical padded base64 of 24 to 64 bytes (Standard
      Webhooks 1.0: 192 to 512 bits); the key is those bytes.
    - [bearer_v1] and [cloudevents_v1]: after
      {!Secret_text.strip_one_final_newline}, a token of visible ASCII
      ([!] to [~]), not empty.
    - The other protocols: after {!Secret_text.strip_one_final_newline},
      not empty; the key is that text, bytes as they are.

    The error never holds key bytes. *)

val is_one_segment : string -> bool
(** Whether a name can stand in a connection's address, and name the directory
    of an installation's keys. *)

val endpoint_prefix : string
(** What every {!endpoint_path} starts with, its last slash included. *)

val endpoint_path : installation_id:string -> binding_id:string -> string
(** The path a sender posts an inbound connection's events to. *)

val named_event_id : installation_id:string -> binding_id:string -> delivery_id:string -> string
(** The event that a delivery with its own ID becomes, on the first arrival
    and on a retry. *)
