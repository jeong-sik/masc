(** The ranges a Keeper's lane refused, held by its writer between asks
    (RFC librarian-call-only-proposes §7.6, §21.2).

    Without them every commit would ask the widest width again and be
    refused again. A refused range is held with its size and with how much
    of it is still unread. The next ask is no wider than the innermost
    range, and asks all of a range only after part of it was committed.

    The writer holds this in memory and nothing of it is on disk. Time does
    not change it; only the events §7.6 names do. A boot starts with none,
    and so do a declaration of another lane value, a restart of reading and
    an adoption. Nothing here reads a file or a clock.

    [proofs/librarian_width/LibrarianWidthLaws.v] supplies the extracted
    transitions. Coordinates count physical spans and readable items
    within the first span. An unchanged item sequence is required to
    interpret the narrower item count as a shorter file prefix.

    {v
    Rocq                                 here
    unit_ranges, item_ranges             t
    Range size remaining                 one refused range
    next, limit                          next
    within                               within
    offer                                offered.units, offered.head_items
    bill, passed_count                   passed
    sub, committed                       committed
    push, refused                        refused
    smaller                              next (refused t ~asked w)
    wider                                breadth's Wider
    v} *)

(** One or more: no width is narrower than one item. *)
type count = private int

type width =
  | All (** Every unit not yet read. *)
  | Units of count
  (** The first this many units that hold items, with the units that hold
      none among them. *)
  | Items of count (** The first this many unread items of the first unit that holds items. *)

(** The first unread item alone: what a question that shows one item and
    no Memory reads (§7.4, [Read_item_alone]). *)
val head_item : width

(** What one question carried, as the ask that made it counted (§7.1). *)
type offered =
  { units : int (** Units that hold items. A unit that holds none is not counted. *)
  ; head_items : int (** Items of the first unit that holds items. *)
  }

(** A question that carried more than one item. Only {!breadth} makes one. *)
type wider = private offered

type breadth =
  | One_item
  (** The question carried one item: the bottom (§7.4). A question of no
      unit is never made. *)
  | Wider of wider

val breadth : offered -> breadth

(** How much a commit passed of what its question carried. A skip passes
    what its question would have carried. *)
type passed =
  | Whole_units of int (** Every unit carried, the last read whole. *)
  | Head_items of int (** Items of the first unit, which goes on after them. *)

(** A commit through [within]: [Whole] passed every unit carried, [Item _]
    the head's items and not the head. *)
val passed : offered -> Librarian_log.within -> passed

type t

val empty : t

(** A refusal of a question asked at [asked]. The units it carried go onto
    the units level for [All] and [Units _]. A question of one unit puts its
    items onto the items level. A level whose innermost range is exactly
    this count and still whole takes nothing: a range refused again from
    the same place is the same range. One partly committed and refused for
    what is left is another range. *)
val refused : t -> asked:width -> wider -> t

(** A commit: every range of the level it passed counts that many less, and
    one with nothing left is dropped. Whole units end the head, so the items
    level is emptied. A nonpositive movement leaves both levels unchanged. *)
val committed : t -> passed -> t

(** The width of the next ask, from the innermost range, the items level
    first. A range still whole is asked by half, rounded down; one partly
    committed is asked for what is left. With no range it is [All]. *)
val next : t -> width

(** [within ~most width] is [width] carrying at most [most] units, a positive
    count. [All] becomes the first [most] units, and a width of items stays
    as it is. A question asked at it still fits [width], so what holds of
    {!next} holds of it, and the units left are asked right after its
    commit. *)
val within : most:int -> width -> width
