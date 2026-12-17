
(** val fst : ('a1 * 'a2) -> 'a1 **)

let fst = function
| (x, _) -> x

(** val snd : ('a1 * 'a2) -> 'a2 **)

let snd = function
| (_, y) -> y



module Nat =
 struct
 end

type 'text descriptor = { suite_name : 'text; logical_name : 'text;
                          proof_path : 'text; extraction_path : 'text;
                          listed : int }

type 'text observation =
| Source_unreadable
| Inventory_drift
| Digest_drift
| Compared of 'text option

type failure =
| Bad_report
| Different_inventory
| Unreadable
| Different_inputs

type 'suite verdict =
| Reject of failure
| Accept of ('suite * int) list

(** val agrees :
    ('a1 -> 'a1 -> bool) -> 'a1 descriptor -> 'a1 descriptor -> bool **)

let agrees same x y =
  (&&)
    ((&&)
      ((&&)
        ((&&) (same x.suite_name y.suite_name)
          (same x.logical_name y.logical_name))
        (same x.proof_path y.proof_path))
      (same x.extraction_path y.extraction_path))
    ((=) x.listed y.listed)

type 'text row = 'text descriptor * int

(** val valid : int -> 'a1 row -> bool **)

let valid limit item =
  (&&) ((&&) ((<) 0 (fst item).listed) ((<=) (fst item).listed (snd item)))
    ((<=) (snd item) limit)

(** val align :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a1 descriptor) -> int -> 'a2 list -> 'a1
    row list -> ('a2 * int) list -> 'a2 verdict **)

let align same describe limit =
  let rec align0 suites rows acc =
    match suites with
    | [] ->
      (match rows with
       | [] -> Accept (Stdlib.List.rev acc)
       | _ :: _ -> Reject Different_inventory)
    | s :: more ->
      (match rows with
       | [] -> Reject Different_inventory
       | item :: rest ->
         if valid limit item
         then if agrees same (describe s) (fst item)
              then align0 more rest ((s, (snd item)) :: acc)
              else Reject Different_inventory
         else Reject Bad_report)
  in align0

(** val settle :
    ('a1 -> 'a1 -> bool) -> 'a1 -> ('a2 * int) list -> 'a1 observation -> 'a2
    verdict **)

let settle same original counts = function
| Source_unreadable -> Reject Unreadable
| Inventory_drift -> Reject Different_inventory
| Digest_drift -> Reject Different_inputs
| Compared published ->
  (match published with
   | Some current ->
     if same original current then Accept counts else Reject Bad_report
   | None -> Reject Bad_report)

(** val review :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a1 descriptor) -> int -> 'a2 list -> 'a1
    row list -> 'a1 -> (unit -> 'a1 observation) -> 'a2 verdict **)

let review same describe limit suites rows original compare_inputs =
  match suites with
  | [] -> Reject Different_inventory
  | _ :: _ ->
    (match align same describe limit suites rows [] with
     | Reject reason -> Reject reason
     | Accept counts -> settle same original counts (compare_inputs ()))

module Publication =
 struct
  (** val prepare :
      ('a1 -> 'a1 -> bool) -> ('a2 -> 'a1 descriptor) -> int -> 'a2 list ->
      'a1 row list -> 'a2 verdict **)

  let prepare same describe limit suites rows =
    match suites with
    | [] -> Reject Different_inventory
    | _ :: _ -> align same describe limit suites rows []

  (** val finish :
      ('a1 -> 'a1 -> bool) -> 'a1 -> ('a2 * int) list -> 'a1 option -> (unit
      -> 'a1 observation) -> 'a2 verdict **)

  let finish same original counts published confirm =
    match published with
    | Some bytes ->
      if same original bytes
      then settle same original counts (confirm ())
      else Reject Bad_report
    | None -> Reject Bad_report
 end

module Refresh =
 struct
  type notification =
  | Invalidate
  | Unchanged

  type ('generation, 'failure) event =
  | Armed of 'generation * bool
  | Batch of notification * bool
  | Lost
  | Failed of 'failure

  type ('generation, 'failure) action =
  | Listen of 'generation * notification
  | Rebind
  | Retry of 'failure

  (** val decide : 'a1 option -> ('a1, 'a2) event -> ('a1, 'a2) action **)

  let decide current = function
  | Armed (fresh, confirmed) ->
    if confirmed then Listen (fresh, Invalidate) else Rebind
  | Batch (affected, drift) ->
    if drift
    then Rebind
    else (match current with
          | Some live -> Listen (live, affected)
          | None -> Rebind)
  | Lost -> Rebind
  | Failed why -> Retry why
 end

module Reply =
 struct
  (** val accepts : ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 -> bool **)

  let accepts same pending incoming =
    match pending with
    | Some ticket -> same ticket incoming
    | None -> false
 end
