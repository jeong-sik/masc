(** An IANA time zone read from the system's TZif files, the files Python's
    [zoneinfo] reads (RFC 8536). It maps instants to local days and local
    clock readings back to instants. Over every zone the system
    ships, at 408 instants from 1900 to 2100, both answers equal
    [zoneinfo]'s. Where a footer rule moves a change across a year, the
    answer is POSIX's, which zoneinfo does not always give. *)

type t

val search_path : string list
(** Where a zone file is looked for, in order: the folders Python's
    [zoneinfo] searches by default. *)

val is_region_key : string -> bool
(** A structurally valid multi-part zone key, excluding the alternate
    [posix] and leap-second [right] trees. Does not open a file. *)

val load : ?search_path:string list -> string -> (t, string) result
(** The zone a key such as [Asia/Seoul] names. A key with a character other
    than letters, digits, [_], [-], [+] and [/], or with an empty segment (so
    also an empty or absolute key), is refused, as is a file that is not
    TZif. A folder without the file passes the search to the next one; a
    file that is there but cannot be read, such as a folder or one without
    read permission, is refused with the system's reason. *)

val of_tzif : string -> (t, string) result
(** A zone from the bytes of a TZif file of version 1 to 4. The 64-bit
    block is read and the version 1 block skipped; the footer rule answers
    instants after the last transition. A footer whose daylight dates are
    not of the [Mm.w.d] form, or that names daylight time without them, is
    refused, as is a number longer than its field. An offset past 24:59:59,
    in the footer or in a local time type, is refused, as is a second header
    naming another version than the first. A 64-bit transition time beyond
    [int] is read as [min_int] or [max_int]. *)

val offset_seconds : t -> int -> int
(** Seconds east of UTC at an instant, in whole seconds since the epoch.
    Before the first transition the first local time type applies (RFC
    8536 3.2; zoneinfo takes the first standard-time type, which differs
    only for a file whose type 0 is daylight time; no shipped zone's is).
    After it the footer rule gives the latest change at or before the
    instant. The arithmetic holds within 10{^15} seconds of the epoch. *)

val local_day : t -> int -> int
(** The local date of an instant as days since 1970-01-01. *)

val hourly : t -> minute:int -> (int -> int * int)
(** [hourly zone ~minute] locates the last occurrence at or before a
    Unix second and the first strictly after it, for minute 0 to 59 of
    every local hour. A skipped minute has no occurrence. A repeated
    minute has both, including when the offset changes by half an hour.
    Build the lookup once per minute and zone. *)

val first_instant : t -> local:int -> int option
(** The first UTC instant for [local] whole seconds on the local clock
    since 1970-01-01, or [None] for a gap. Apply once to the zone to
    share the offset set across a calendar search. *)

val repeating_from_day : t -> int option
(** A local day after which only the annual footer rule or a fixed
    offset applies. [None] means this holds for every day. *)
