(** Rate Limiting for masc

    Provides token bucket rate limiting per client/agent.

    The numbers come from runtime.toml [transport] through
    [Env_config.Rate_bucket] and [Env_config.RateLimit]. MASC_RATE_LIMIT,
    MASC_RATE_BURST, MASC_AGENT_RATE_LIMIT and MASC_AGENT_RATE_BURST in the
    environment come before the file.

    @since 0.4.0 *)

(** {1 Types} *)

(** Opaque rate limiter instance. *)
type t

(** {1 Limiter Creation} *)

(** The values come from [Env_config.Rate_bucket], read when called. This
    module used to restate them and the copies drifted apart, so it no longer
    does. *)
val rate_of_config : unit -> float
val burst_of_config : unit -> int
val agent_rate_of_config : unit -> float
(** Per-agent rate ([Env_config.Rate_bucket.agent_rate]). *)
val agent_burst_of_config : unit -> int
(** Per-agent burst ([Env_config.Rate_bucket.agent_burst]). *)
val rate : t -> float
val burst : t -> int
val create : rate:float -> burst:int -> unit -> t
val create_of_config : unit -> t
val create_agent_of_config : unit -> t
(** Like [create_of_config] but uses the per-agent rate/burst config. *)

(** {1 Rate Checking} *)

(** [check limiter ~key] consumes one token for [key].
    Returns [true] if the request is allowed, [false] if rate limited. *)
val check : t -> key:string -> bool

(** [remaining limiter ~key] returns available tokens for [key]. *)
val remaining : t -> key:string -> int

(** {1 Global Instance} *)

val check_global : key:string -> bool
val remaining_global : key:string -> int

(** {1 Per-Agent Global Instance} *)

val check_agent_global : key:string -> bool
(** [check_agent_global ~key] consumes one per-agent token.
    Returns [true] if allowed, [false] if rate-limited. *)

val remaining_agent_global : key:string -> int
(** Available per-agent tokens for [key]. *)

val headers_agent_global : key:string -> (string * string) list
(** Rate-limit headers ([X-RateLimit-Limit] / [X-RateLimit-Remaining]) for
    the per-agent limiter at [key]. *)

(** {1 HTTP Helpers} *)

val headers : t -> key:string -> (string * string) list
val too_many_requests_body : unit -> string
val too_many_agent_requests_body : unit -> string
(** JSON body for per-agent 429 responses. *)

val headers_global : key:string -> (string * string) list

(** {1 Client Address Key Extraction} *)

val key_of_sockaddr : Eio.Net.Sockaddr.stream -> string

(** {1 Agent Key Extraction} *)

val agent_key_of_token_or_name :
  ?token:string -> ?agent_name:string -> unit -> string option
(** Derive a per-agent rate-limit key from a bearer [token] (first 32 hex
    chars of its SHA-256, prefixed ["token:"]) or from [agent_name]
    (prefixed ["agent:"]).  [token] is tried first.  Returns [None] when
    neither is provided. *)

(** {1 Global Startup Helper} *)

val start_global_cleanup_loop : sw:Eio.Switch.t -> clock:_ Eio.Time.clock -> unit
(** Start cleanup loops for both the per-IP and per-agent global limiters.
    Call once at server startup.

    Contract: each cleanup loop is a never-ending fiber forked on [sw].
    [sw] must be ended by cancellation (e.g. server shutdown), never by
    drain — a caller that returns normally from [Switch.run] with this
    loop forked will hang until the CI wall-clock cutoff. *)

(** {1 Testing} *)

module For_testing : sig
  type stored_bucket = { tokens : float; last_update : float }
  (** The bucket exactly as [check] last wrote it, before any refill.
      [remaining] never writes, so this record changes only when [check]
      runs for the key. *)

  val stored_bucket : t -> key:string -> stored_bucket option
  (** [None] when [key] has no bucket. Reading it does not refill. *)

  val stored_agent_global_bucket : key:string -> stored_bucket option
  (** [stored_bucket] for the per-agent global limiter. *)

  val global : unit -> t
  (** The per-client-address limiter behind [check_global]. *)

  val agent_global : unit -> t
  (** The per-agent limiter behind [check_agent_global]. *)

  val tokens_after_one_check :
    t -> before:stored_bucket option -> at:float -> float
  (** The tokens [check] stores when it runs once at [at] on a bucket that
      was [before] ([None]: no bucket yet). *)

  val checked_exactly_once :
    t -> key:string -> before:stored_bucket option -> bool
  (** [true] when the stored bucket for [key] is what one [check] after
      [before] writes. Unlike two [remaining] readings, this does not depend on
      how much refills between the reads. Two checks are told apart only while
      the first one leaves the bucket below burst at the second. *)
end
