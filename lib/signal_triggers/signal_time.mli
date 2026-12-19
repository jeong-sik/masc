(** A wall-clock reading in seconds since the Unix epoch, as [time.time()]
    gives it, that Python's [datetime] can show: from
    0001-01-01T00:00:00 to 9999-12-31T23:59:59.999999 UTC once rounded to
    the microsecond. *)

type t

val of_seconds : float -> t option
(** [None] for NaN, an infinity, or a time outside those years, where
    [datetime.fromtimestamp] raises. *)

val seconds : t -> float

val isoformat_utc : t -> string
(** [datetime.fromtimestamp(seconds, timezone.utc).isoformat()]:
    [YYYY-MM-DDTHH:MM:SS+00:00], with [.ffffff] before the offset when the
    microseconds are not zero. The fraction is rounded to the microsecond
    half to even, from the fractional part times 1e6 in floating point, as
    CPython rounds it. *)
