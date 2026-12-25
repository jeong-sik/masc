(** Official Relay GraphQL Cursor Connections Specification
    ({https://relay.dev/graphql/connections.htm}).

    Provides ordered keyset/identity-anchored cursors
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
          {!slice_by_key} before cursor/window slicing (not necessarily an
          unbounded historical or full-store total). *)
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

val cursor_of_text : prefix:string -> string -> string
(** [cursor_of_text ~prefix text] returns [Base64("<prefix>:<text>")].
    @raise Invalid_argument if [prefix = ""] or [prefix] contains [':']. *)

val text_of_cursor : prefix:string -> string -> (string, string) result
(** The text {!cursor_of_text} wrote. [Error] when the cursor is not canonical
    Base64 or has another prefix. *)

val encode_key_cursor : 'k key_codec -> 'k -> string
(** [encode_key_cursor codec key] is {!cursor_of_text} of
    [codec.encode_key key], and raises as it does. *)

val decode_key_cursor : 'k key_codec -> string -> ('k, string) result
(** [decode_key_cursor codec cursor] strictly decodes [cursor], verifying
    canonical Base64, exact ["<codec.prefix>:"] prefix, and
    [codec.decode_key]. *)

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
      an unbounded store total).
    - [HasPreviousPage]: with [last], whether more than [last] edges remain
      after cursor filtering; without it, whether [after] left any edge out.
    - [HasNextPage]: with [first], whether more than [first] edges remain
      after cursor filtering; without it, whether [before] left any edge out.
    - [start_cursor] and [end_cursor] are [None] when [edges = []], and the
      first/last returned edge cursors otherwise. *)
