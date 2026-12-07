(** Normalize GraphQL JSON responses for [atdgen] decoders (RFC #57418 §3.4).

    GraphQL represents union values as objects carrying ["__typename": "T"],
    whereas [atdgen] expects two-element JSON arrays [["T", {...}]]. Payload-less
    enums are plain strings in both encodings. *)

val normalize_unions : Yojson.Safe.t -> Yojson.Safe.t
(** Recursively rewrite any JSON object containing a string ["__typename"] field
    into [[tag, {...without_typename...}]]. *)

val extract_normalized_data : Yojson.Safe.t -> (Yojson.Safe.t, string) result
(** Validate a top-level GraphQL response envelope. Fails closed when [errors]
    is non-empty or malformed, or when [data] is missing or not a JSON object.
    On success, returns [normalize_unions data]. *)
