(** Normalize GraphQL JSON responses for [atdgen] decoders (RFC #57418 §3.4).

    GraphQL represents union values as objects carrying ["__typename": "T"],
    whereas [atdgen] expects two-element JSON arrays [["T", {...}]]. Payload-less
    enums are plain strings in both encodings. *)

val normalize_unions : Yojson.Safe.t -> Yojson.Safe.t
(** Recursively rewrite any JSON object containing a string ["__typename"] field
    into [[tag, {...without_typename...}]]. *)

val denormalize_unions : Yojson.Safe.t -> Yojson.Safe.t
(** Inverse of {!normalize_unions} for [atdgen] writer output: recursively
    rewrite any two-element JSON array [[tag, {...fields...}]] where [tag] is a
    string and the second element is an object into
    [{"__typename": tag, ...without_typename...}]. Existing ["__typename"] keys
    in [fields] are stripped. Homogeneous arrays and scalars stay unchanged. *)

val wrap_graphql_data : Yojson.Safe.t -> Yojson.Safe.t
(** Wrap an [atdgen]-serialized GraphQL [data] JSON value in a top-level
    [{"data": ...}] envelope after {!denormalize_unions}. *)

val extract_data : Yojson.Safe.t -> (Yojson.Safe.t, string) result
(** Check the GraphQL envelope and return the data object directly for
    queries that select no unions. *)

val extract_normalized_data : Yojson.Safe.t -> (Yojson.Safe.t, string) result
(** Validate a top-level GraphQL response envelope. Fails closed when [errors]
    is non-empty or malformed, or when [data] is missing or not a JSON object.
    On success, returns [normalize_unions data]. *)
