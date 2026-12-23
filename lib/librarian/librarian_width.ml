module Laws = Librarian_width_laws

type count = int

type width = Laws.width =
  | All
  | Units of count
  | Items of count

let head_item = Items 1

type offered = Laws.offered =
  { units : int
  ; head_items : int
  }

type wider = offered

type breadth =
  | One_item
  | Wider of wider

let breadth offered =
  if Laws.wider offered then Wider offered else One_item
;;

type passed = Laws.passed =
  | Whole_units of int
  | Head_items of int

let passed offered : Librarian_log.within -> passed = function
  | Whole -> Laws.passed_count offered false
  | Item _ | Bound_item _ -> Laws.passed_count offered true
;;

type t = Laws.memory

let empty = Laws.empty
let refused t ~asked wider = Laws.refused t asked wider
let committed = Laws.committed
let next = Laws.next
let within ~most width = Laws.within most width
