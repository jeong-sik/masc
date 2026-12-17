(** One push message encrypted for one browser subscription (RFC 8291). The
    body is the [aes128gcm] content coding of RFC 8188 with a single record:
    an 86-octet header, then the encrypted text and its 16-octet tag. *)

type subscription_keys
(** A subscription's two keys, read from the browser's [getKey] octets. *)

type subscription_key_error =
  | P256dh_length of int
      (** [p256dh] is not the 65 octets of an uncompressed P-256 point. *)
  | P256dh_not_a_point of Mirage_crypto_ec.error
  | Auth_length of int  (** [auth] is not 16 octets. *)

val subscription_keys :
  p256dh:string -> auth:string -> (subscription_keys, subscription_key_error) result

val subscription_key_error_to_string : subscription_key_error -> string

val p256dh_octets : subscription_keys -> string

val auth_octets : subscription_keys -> string

val max_plaintext_bytes : int
(** 3993 octets: what a body of 4096 octets holds (RFC 8291 section 4). Every
    push service accepts a body of 4096 octets (RFC 8030 section 7.2). *)

type plaintext

type plaintext_error = Too_long of { length : int }

val plaintext : string -> (plaintext, plaintext_error) result
(** [Too_long] when the text is over {!max_plaintext_bytes}. *)

type salt

type salt_error = Salt_length of int  (** not 16 octets *)

val salt_of_octets : string -> (salt, salt_error) result

type sender
(** The application server's key pair for one message. RFC 8291 section 3.1
    makes a new pair for every message, and {!encrypt} does. *)

val sender_of_private_octets : string -> (sender, Mirage_crypto_ec.error) result

val seal :
  salt:salt -> sender:sender -> subscription_keys -> plaintext ->
  (string, Mirage_crypto_ec.error) result
(** The body for the given salt and sender key. [Error] when the key exchange
    refuses the browser's key. A salt and sender key pair used twice for one
    subscription repeat the AES-GCM nonce, so only {!encrypt} sends: [seal]
    exists to check RFC 8291 Appendix A. *)

val encrypt : subscription_keys -> plaintext -> (string, Mirage_crypto_ec.error) result
(** {!seal} with a random salt and a new sender key pair. *)

val exchange_error_to_string : Mirage_crypto_ec.error -> string
(** One line for a log, so a caller need not name the curve library. *)
