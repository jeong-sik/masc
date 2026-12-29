(** Bounded observations of a station's automatic speech. Only fixed
    categories and numeric protocol codes leave the renderer. *)

type t

val create : now:(unit -> float) -> t

type fingerprint
type key
(** One uninterrupted use of a credential by this station. Rotating away
    and back starts a new use, even when the secret is identical. *)

val fingerprint : string -> fingerprint
val activate : t -> fingerprint -> key
val equal_key : key -> key -> bool
val admit : t -> key -> bool
(** A different key starts with no verdict. The same explicitly rejected
    key is skipped across all speakers and readers of this station. *)
val is_current : t -> key -> bool
(** Whether a late failure may still impose a rest on this credential. *)

val accepted : t -> key -> unit

type detail = Invalid_key | Quota | Voice_not_found | Unspecified

type issue =
  | Http of int * detail
  | Websocket of int option
  | Timeout
  | Connection
  | Invalid_audio
  | Processing
  | Unavailable
  | No_voice

val http : int -> string -> issue
(** Read only a bounded [detail.status] of an error response. *)

val failed : ?key:key -> t -> Radio_voices_laws.reader -> issue -> unit
(** Ignore failures of an earlier credential once the station has switched. *)

val rendered :
  t -> requested:Radio_voices_laws.reader -> used:Radio_voices_laws.reader -> alternate:bool -> unit
(** Record a fresh rendering. Cache hits and private auditions cannot attest
    to a new recording for this station. *)

val snapshot : t -> fingerprint option -> Yojson.Safe.t
(** Read the observations for the operator. Looking at the currently
    configured key changes no verdict and makes no network request. *)
