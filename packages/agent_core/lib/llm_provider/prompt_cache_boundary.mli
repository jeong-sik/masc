(** Explicit cache markers before turn-local context. Splitting the list
    never changes a message's role, authority or position. *)

val compaction_anchor_marker_key : string
val is_compaction_anchor : _ Types.message_with -> bool
(** Only an [Outside_context] carrying the host's boolean marker is an
    archive summary. Text resembling a summary is ordinary input. *)

type prior_outside =
  | Only_anchors
  | Allow_history
      (** Chat Completions also permits earlier outside text in history. *)

val split :
  prior_outside:prior_outside ->
  'a Types.message_with list ->
  ('a Types.message_with list * 'a Types.message_with list) option
(** [Some (prefix, tail)] for a nonempty tail of fresh outside and System
    context. [None] if the tail is absent or other fresh context interrupts
    the prefix. The codec still checks which prefix blocks it can mark. *)

val mark_last :
  marked:('item -> 'wire option) ->
  plain:('item -> 'wire) ->
  'item list ->
  'wire list option
(** The items with the marker on the last one [marked] can put it on, and
    [plain] for every other. [None] when it can go on none of them. *)

val retained_context_before_results : _ Types.message_with list -> int option
(** Zero-based index of the latest retained outside context that follows
    the caller's input, if that turn contains a tool result. Later context
    supplied between tool calls is already behind the first result.
    A fresh input does not change the preceding turn's boundary. *)
