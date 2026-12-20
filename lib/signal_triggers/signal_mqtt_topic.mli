(** MQTT 3.1.1 topic filters and topic names as the signal-triggers
    bridge checked them: [validate_mqtt_topic_filter] and
    [mqtt_topic_matches] of [detectors.py]. *)

val max_string : int
(** 65,535: the longest MQTT UTF-8 string (1.5.3), a filter or topic name
    included. *)

val nul : char
(** U+0000, which no MQTT UTF-8 string holds (MQTT-1.5.3-2). *)

type filter
(** A filter split into its levels: a name, [+] or a last [#]. *)

type filter_error =
  | Empty_or_nul  (** Empty, or holds a NUL. *)
  | Bad_hash  (** A [#] that is not a whole last level. *)
  | Bad_plus  (** A [+] that is not a whole level. *)
  | Filter_not_utf8
  | Filter_too_long  (** Past {!max_string} bytes. *)

val filter : string -> (filter, filter_error) result
(** [validate_mqtt_topic_filter]: levels split at [/], each checked in
    order for [#] then [+]; then the text must be UTF-8 and at most
    {!max_string} bytes, which Python found only when it encoded
    SUBSCRIBE. *)

val text : filter -> string

val is_name : string -> bool
(** A topic name a client may publish to: not empty, without NUL, [+] or
    [#]. *)

val matches : filter -> string -> bool
(** [mqtt_topic_matches]: a topic name ({!is_name}) matches when each
    level equals the filter's, [+] standing for one level and [#] for the
    rest, the parent level included. A filter that starts with [#] or [+]
    matches no topic that starts with [$]. *)
