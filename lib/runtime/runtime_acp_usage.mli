(** One client's usage frame. A zero is a measurement. None means the frame
    did not supply a usable count on that axis. Occupancy is independent. *)

type usage =
  { input_tokens : int option
  ; output_tokens : int option
  ; cached_read_tokens : int option
  ; cached_write_tokens : int option
  ; thought_tokens : int option
  ; total_tokens : int option
  ; context_used : int option
  ; context_size : int option
  }

val empty_usage : usage

val nonnegative : int option -> int option

type normalized_usage =
  { input : int option
  ; output : int option
  ; cache_read : int option
  ; cache_write : int option
  }

val normalize_usage : Runtime_acp_driver.driver -> usage -> normalized_usage
(** Apply the driver's declared wire convention. An inclusive input is
    authoritative even if the cache components conflict with it. In that
    case neither cache component can be used to explain that input. *)

val supersedes : driver:Runtime_acp_driver.driver -> previous:usage -> usage -> bool
(** Inside one prompt, a reported zero is a reading, but it cannot
    erase an already counted request. Use the same rule for stream and
    terminal reports, after applying the driver's accounting convention. *)

val valid_usage_counts : Runtime_acp_driver.usage_count_span -> int option -> int option -> bool
(** A session baseline requires both primary counts in the same frame.
    A per-prompt frame can report a single axis. *)

val decode_payload :
  channel:Runtime_acp_driver.usage_channel -> span:Runtime_acp_driver.usage_count_span ->
  Yojson.Safe.t -> usage
