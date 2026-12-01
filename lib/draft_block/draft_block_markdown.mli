(** Lossless Markdown roundtrip for {!Draft_block.body} using [cmarkit] 0.4.0
    in non-strict mode (tables, task lists, math extensions).

    Callouts use GitHub-alert blockquotes ([> [!NOTE]], [> [!WARNING]],
    [> [!DECISION]]). Toggles use explicit fenced containers
    ([:::toggle <summary> ... :::]). Unsupported structures (HTML blocks,
    inline HTML, footnotes, nested lists, heading levels > 3, etc.) and any
    input whose rendered Markdown diverges from the original [cmarkit] semantic
    AST are strictly rejected with {!Unsupported_markdown}.

    Intentional canonical normalizations preserved across roundtrip:
    - Ordered lists normalize to [1.]-based numbering (custom start numbers
      such as [5.] become [1.]).
    - Loose lists (items separated by blank lines) normalize to tight lists.
    - Table column alignment markers ([:--], [--:], [:--:]) normalize to [---].
    - Fenced code block extra info tokens after the language identifier
      (such as [title=x]) are dropped, keeping only the language name.
    - Display math fences ([$$ ... $$]) normalize to [```math ... ```]. *)

type doc_node =
  { body : Draft_block.body
  ; children : doc_node list
      (** Non-empty only when [body] is [Toggle _]. *)
  }

val equal_doc_node : doc_node -> doc_node -> bool

type unsupported_structure =
  | Html_block
  | Inline_html
  | Footnote_definition
  | Nested_list
  | Nested_blockquote
  | Link_reference_definition
  | Heading_level of int
  | Mixed_list
  | Unsupported_task_marker
  | Unbalanced_toggle
  | Malformed_toggle
  | Malformed_table
  | Multiple_blocks_in_list_item
  | Lossy_roundtrip
  | Unknown_cmarkit_block

val unsupported_structure_to_string : unsupported_structure -> string

type parse_error =
  | Unsupported_markdown of { line : int; structure : unsupported_structure }
  | Invalid_body of { line : int; error : Draft_block.body_error }
  | Invalid_utf8

val parse_error_to_string : parse_error -> string

val parse :
  ?is_keeper:(Keeper_id.Keeper_name.t -> bool) ->
  string ->
  (doc_node list, parse_error) result
(** Parse a Markdown document into a tree of {!doc_node}s. [is_keeper] defaults
    to [fun _ -> false] so opening a published artifact does not fabricate
    mentions unless a keeper predicate is provided. *)

val parse_flat :
  ?is_keeper:(Keeper_id.Keeper_name.t -> bool) ->
  string ->
  (Draft_block.body list, parse_error) result
(** Parse a Markdown document with no nested toggle children into a flat list
    of {!Draft_block.body} values. Toggle blocks without children are allowed;
    a toggle containing children is rejected as [Malformed_toggle]. *)

val render_body : Draft_block.body -> string
(** Render one block body to canonical Markdown source (without Toggle children). *)

val render : doc_node list -> string
(** Render a full document tree to canonical Markdown source separated by blank
    lines. *)

val render_flat : Draft_block.body list -> string
(** Render a flat list of block bodies to canonical Markdown source. *)
