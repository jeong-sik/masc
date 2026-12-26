(** Shared viewport scrolling and index clamping helpers across all TUI domain
    sub-stores. *)

val default_viewport_rows : int
(** Default visible row budget ([15]) used when a caller does not supply an
    explicit [viewport_rows]. *)

val past_the_end : int
(** The step Home and End take, longer than any list here: what moves holds
    itself to its own range, so the step lands on the first or the last row. *)

val adjust_scroll : ?viewport_rows:int -> scroll:int -> int -> int
(** Symmetric viewport scroll adjustment: pulls [scroll] up when [selected]
    moves above the top edge, pushes [scroll] down when [selected] moves past
    the bottom edge, and holds [scroll] steady inside the viewport. *)

val follow : viewport_rows:int -> scroll:int -> from:int -> int -> int
(** [follow ~viewport_rows ~scroll ~from selected] is the scroll once the
    selection has moved from the row [from] to [selected]. It starts from what the
    screen shows of [from], which is not [scroll] when the window got lower or the
    list was replaced. *)

val adjust_grouped_scroll :
  ?viewport_rows:int -> scroll:int -> header_row:int -> int -> int
(** Grouped-list scroll adjustment that restores a group's [header_row] when
    moving back to its first member or index [0]. *)

val clamp_scroll : ?max_scroll:int -> int -> int
(** Clamp a free-scroll offset into [[0; max_scroll]] (or [[0; +inf)] when
    [max_scroll] is omitted). *)
