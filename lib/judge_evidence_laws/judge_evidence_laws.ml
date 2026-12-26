
(** val app : 'a1 list -> 'a1 list -> 'a1 list **)

let app x =
  let rec app0 l m =
    match l with
    | [] -> m
    | a :: l1 -> a :: (app0 l1 m)
  in app0 x

(** val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list **)

let map f =
  let rec map0 = function
  | [] -> []
  | a :: l0 -> (f a) :: (map0 l0)
  in map0

(** val newest_that_fit :
    ('a2 -> 'a1 -> 'a2 option) -> 'a2 -> 'a1 list -> 'a1 list * 'a1 list **)

let newest_that_fit spend =
  let rec newest_that_fit0 r items = match items with
  | [] -> ([], [])
  | newest :: older ->
    (match spend r newest with
     | Some after ->
       let (shown, rest) = newest_that_fit0 after older in
       ((newest :: shown), rest)
     | None -> ([], items))
  in newest_that_fit0

(** val held :
    ('a2 -> 'a1 -> 'a2 option) -> ('a1 -> 'a1) -> 'a2 -> 'a1 list -> 'a1 list **)

let held spend drop r items =
  let (shown, rest) = newest_that_fit spend r items in
  app shown (map drop rest)
