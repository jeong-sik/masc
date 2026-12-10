(** Dashboard utility primitives — small time/option/JSON helpers and the
    tone ADT the dashboard execution projection uses instead of ad-hoc
    string matching. *)

(** {1 Time} *)

val parse_iso_opt : string option -> float option
(** Parse an RFC 3339 timestamp via {!Masc_domain.parse_iso8601_opt}.
    Returns [None] for [None], empty/whitespace strings, or parse failures. *)

(** {1 Options} *)

val first_some : 'a option -> 'a option -> 'a option
(** Return the first [Some], or the second. *)

(** {1 JSON helpers} *)

val member_assoc : string -> Yojson.Safe.t -> Yojson.Safe.t
(** Lookup [key] inside [`Assoc fields], returning [`Null] if missing or
    if the input is not an [`Assoc]. *)

val string_field : ?default:string -> string -> Yojson.Safe.t -> string
(** Read [key] as a [`String]. Default [""]. *)

(** {1 Tone} *)

(** Severity indicator for UI rendering — eliminates catch-all string
    matching, serialized only at JSON boundaries via {!string_of_tone}. *)
type tone = Tone_ok | Tone_warn | Tone_bad

val string_of_tone : tone -> string
val tone_of_string : string -> tone option
(** Strict inverse of {!string_of_tone}; [None] outside the closed set. *)
val tone_rank : tone -> int
