(** The open-file soft limit of a process whose Eio loop waits with poll(2).

    macOS poll(2) returns [EINVAL] when its descriptor count is above
    [OPEN_MAX] (10240), whatever [RLIMIT_NOFILE] allows. eio_posix passes the
    highest waited descriptor number plus one as that count, and the
    [EINVAL] leaves its scheduler, so the whole process exits (#54638). A soft
    limit at [OPEN_MAX] makes the kernel refuse the descriptor itself: the
    operation that opens one past it gets [EMFILE].

    On other platforms poll(2) accepts every descriptor number below the soft
    limit, and nothing changes. *)

type outcome =
  | No_poll_ceiling
      (** poll(2) here takes every descriptor below the soft limit. *)
  | Within_poll_ceiling
      (** The soft limit was already at or below [OPEN_MAX]. *)
  | Lowered_to_poll_ceiling of
      { previous_soft : int
            (** [max_int] when the previous soft limit was unlimited. *)
      ; ceiling : int
      }
      (** The soft limit is now [ceiling]. The hard limit is unchanged, so a
          child process can raise its own soft limit again. *)

val apply : unit -> outcome
(** On macOS, lowers the soft [RLIMIT_NOFILE] to [OPEN_MAX] when it is above.
    Call it before the process opens descriptors that it waits on.
    @raise Unix.Unix_error when getrlimit or setrlimit fails. *)
