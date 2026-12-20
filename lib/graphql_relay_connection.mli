(** Official Relay GraphQL Cursor Connections Specification
    ({https://relay.dev/graphql/connections.htm}).

    Provides both opaque Base64 offset cursors ([Base64("<prefix>:<index>")])
    and ordered keyset/identity-anchored cursors
    ([Base64("<prefix>:<encoded-key>")]), with spec-compliant forward
    ([first]/[after]) and backward ([last]/[before]) slicing plus exact
    [PageInfo] and windowed [totalCount] calculation. *)

type page_info = {
  has_next_page : bool;
  has_previous_page : bool;
  start_cursor : string option;
  end_cursor : string option;
}

type 'a edge = {
  node : 'a;
  cursor : string;
}

val page_info :
  has_next_page:bool -> has_previous_page:bool -> 'a edge list -> page_info
(** Derive both cursors from the edges actually returned to the client. *)

type 'a connection = {
  edges : 'a edge list;
  page_info : page_info;
  total_count : int;
      (** Number of elements in the backing snapshot/windowed list passed to
          {!slice} or {!slice_by_key} before cursor/window slicing (not
          necessarily an unbounded historical or full-store total). *)
}

type 'k key_codec = {
  prefix : string;
  encode_key : 'k -> string;
  decode_key : string -> ('k, string) result;
  equal_key : 'k -> 'k -> bool;
  compare_key : 'k -> 'k -> int;
}
(** Codec and ordering descriptor for keyset/identity-anchored cursors.
    - [prefix] must be non-empty and must not contain [':'].
    - [equal_key] identifies an exact anchor edge when it is still present in
      the snapshot list.
    - [compare_key] defines the snapshot's canonical sort order
      ([compare_key a b < 0] means [a] precedes [b], [compare_key a b > 0]
      means [a] follows [b]); used as the keyset boundary fallback if an anchor
      edge was evicted between pages. *)

val encode_float_bits_hex : float -> string
val decode_float_bits_hex : string -> (float, string) result
(** Fixed-width, lowercase IEEE-754 bits. Zero has one representation.
    Only finite cursor timestamps are accepted. *)

val encode_cursor : prefix:string -> int -> string
(** [encode_cursor ~prefix index] returns [Base64("<prefix>:<index>")].
    @raise Invalid_argument if [index < 0], [prefix = ""], or [prefix] contains
    [':']. *)

val decode_cursor : prefix:string -> string -> (int, string) result
(** [decode_cursor ~prefix cursor] strictly decodes [cursor], verifying canonical
    Base64, exact ["<prefix>:"] prefix, and a canonical non-negative ASCII
    integer (["0"] or [[1-9][0-9]*]). *)

val encode_key_cursor : 'k key_codec -> 'k -> string
(** [encode_key_cursor codec key] returns
    [Base64("<codec.prefix>:<codec.encode_key key>")].
    @raise Invalid_argument if [codec.prefix = ""] or [codec.prefix] contains
    [':']. *)

val decode_key_cursor : 'k key_codec -> string -> ('k, string) result
(** [decode_key_cursor codec cursor] strictly decodes [cursor], verifying
    canonical Base64, exact ["<codec.prefix>:"] prefix, and
    [codec.decode_key]. *)

val slice :
  prefix:string ->
  ?first:int ->
  ?after:string ->
  ?last:int ->
  ?before:string ->
  'a list ->
  ('a connection, string) result
(** Slice [items] by positional offset cursors per Relay Cursor Connections
    Specification §4:
    - Rejects negative [first] or [last] and malformed [after] or [before]
      cursors.
    - [ApplyCursorsToEdges]: filters to indices strictly greater than the
      decoded [after] index and strictly less than the decoded [before] index.
    - [EdgesToReturn]: applies [first] (taking from the front) and then [last]
      (taking from the back).
    - [HasPreviousPage]: [true] when [last] is set and more than [last] edges
      remain after cursor filtering; otherwise [true] when [after] is set and
      elements exist prior to the returned window ([total_count > 0]);
      otherwise [false].
    - [HasNextPage]: [true] when [first] is set and more than [first] edges
      remain after cursor filtering; otherwise [true] when [before] is set and
      elements exist at or after the [before] index ([before_idx < total_count]);
      otherwise [false].
    - [start_cursor] and [end_cursor] are [None] when [edges = []], and the
      first/last returned edge cursors otherwise.
    - [total_count] is always [List.length items], i.e. the length of the
      backing snapshot/windowed list before cursor/window slicing. *)

type 'k keyset

val prepare_keyset :
  codec:'k key_codec ->
  ?first:int ->
  ?after:string ->
  ?last:int ->
  ?before:string ->
  unit ->
  ('k keyset, string) result
(** Validate arguments before reading a backing store. *)

val after_key : 'k keyset -> 'k option
(** The validated lower anchor, for snapshots whose ordering is part of
    the cursor. *)

val apply_keyset :
  'k keyset -> key_of:('a -> 'k) -> 'a list -> 'a connection
(** Apply the checked bounds to the snapshot in canonical order. *)

val slice_by_key :
  codec:'k key_codec ->
  key_of:('a -> 'k) ->
  ?first:int ->
  ?after:string ->
  ?last:int ->
  ?before:string ->
  'a list ->
  ('a connection, string) result
(** Slice [items] using identity-anchored keyset cursors per Relay Cursor
    Connections Specification §4:
    - Only returned nodes are encoded. [key_of] must be pure. It can be
      evaluated during both anchor lookup and page encoding.
    - Rejects negative [first] or [last] and malformed [after] or [before]
      cursors.
    - [after] anchoring: if an edge matches [codec.equal_key], drops every edge
      up to and including that anchor (preserving exact position across equal
      sort-key tie-breakers such as insertion sequence); if the anchor was
      evicted, falls back to keeping edges with
      [codec.compare_key (key_of node) after_key > 0].
    - [before] anchoring: if an edge matches [codec.equal_key] in [items], keeps
      only edges strictly preceding that anchor (yielding empty when [before]
      lies at or before [after]); if the anchor was evicted, falls back to
      keeping edges with [codec.compare_key (key_of node) before_key < 0].
    - Applies [first] from the front and then [last] from the back, computing
      [PageInfo] flags against the cursor-filtered window and [total_count] as
      [List.length items] (the snapshot/windowed list length, not necessarily
      an unbounded store total). *)
