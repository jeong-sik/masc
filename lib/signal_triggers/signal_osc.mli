(** Open Sound Control 1.0 messages and bundles, as [decode_osc_packet]
    and [encode_osc_packet] of [detectors.py] read and wrote them. *)

type arg =
  | Int of int32  (** Tag [i]. *)
  | Float of float
      (** Tag [f]: the float32, rounded as Python's [round(value, 6)]
          rounds. *)
  | String of string  (** Tag [s]: UTF-8. *)
  | Blob of string  (** Tag [b]: the bytes. *)
  | True  (** Tag [T]. *)
  | False  (** Tag [F]. *)
  | Nil  (** Tag [N]. *)

type message = { address : string; args : arg list }

val max_args : int
(** 256, [MAX_OSC_ARGS]: type tags one message may carry. *)

val max_bundle_elements : int
(** 128, [MAX_OSC_BUNDLE_ELEMENTS]: elements in one packet, nested bundles
    counted with their elements. *)

val max_bundle_depth : int
(** 8, [MAX_OSC_BUNDLE_DEPTH]: a message inside eight nested bundles is
    refused. *)

(** Why a packet is refused, one constructor per [ValueError] of
    [detectors.py]. *)
type error =
  | Not_a_message  (** Empty, or the first byte is not [/]. *)
  | Unterminated_string  (** No NUL ends a string. *)
  | Not_utf8  (** A string that is not UTF-8. *)
  | Truncated_string_padding  (** The packet ends inside a string's padding. *)
  | Bad_type_tags  (** The type tag string does not start with [,]. *)
  | Too_many_args  (** More than {!max_args} type tags. *)
  | Truncated_int32
  | Truncated_float32
  | Not_finite_float32  (** A NaN or infinite float32. *)
  | Truncated_blob_length
  | Bad_blob_length  (** A negative size, or one past the end. *)
  | Truncated_blob_padding
  | Unsupported_type_tag of string  (** A tag other than [ifsbTFN]: [t], [h] and [d] among them. *)
  | Bundle_too_deep
  | Truncated_bundle_header  (** [#bundle] and its time tag need 16 bytes. *)
  | Truncated_element_header
  | Bad_element_length  (** Not positive, not a multiple of 4, or past the end. *)
  | Too_many_elements

val decode_packet : string -> (message list, error) result
(** The messages of one datagram, in order: a message, or a [#bundle]
    whose elements are messages and bundles. The bundle's time tag is not
    read. A string's padding bytes are not checked for zeros, and bytes
    after a message's last argument are ignored. A type tag string that is
    absent (the packet ends after the address) means no arguments. *)

type encode_error =
  | Address_not_slash  (** The address does not start with [/]. *)
  | Not_a_string of string
      (** The address or a string argument that is not UTF-8 or holds a
          NUL. *)
  | Not_finite of float
  | Float32_overflow of float  (** Finite, but rounds to an infinite float32. *)
  | Blob_too_long  (** Longer than [Int32.max_int] bytes. *)

val encode : string -> arg list -> (string, encode_error) result
(** [encode_osc_packet(address, *args)]: the address, the type tags and
    the arguments, each padded to four bytes. A float is rounded to the
    nearest float32.

    Differs from Python on purpose:
    - A NUL inside the address or a string, or text that is not UTF-8, is
      refused. Python wrote the NUL, and the packet then decoded to other
      text.
    - {!Nil} is written as [N], which {!decode_packet} reads back. Python
      had no value for it. *)

val message_json : message -> Yojson.Safe.t
(** [{"address": ..., "args": [...]}] as the payload carried it: a blob as
    lowercase hex, [Nil] as [null]. *)
