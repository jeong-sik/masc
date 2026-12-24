
type 'a verdict =
| Exact
| Mismatch of 'a list * 'a list * 'a list

(** val mem : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> bool **)

let mem eqb x =
  Stdlib.List.exists (eqb x)

(** val twice : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> bool **)

let twice eqb =
  let rec twice0 x = function
  | [] -> false
  | y :: rest -> if eqb x y then mem eqb x rest else twice0 x rest
  in twice0

(** val unknown_names :
    ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> 'a1 list **)

let unknown_names eqb stated =
  Stdlib.List.filter (fun x -> Stdlib.not (mem eqb x stated))

(** val repeated_names :
    ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> 'a1 list **)

let repeated_names eqb stated names =
  Stdlib.List.filter (fun x -> twice eqb x names) stated

(** val missing_names :
    ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> 'a1 list **)

let missing_names eqb required names =
  Stdlib.List.filter (fun x -> Stdlib.not (mem eqb x names)) required

(** val check :
    ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> 'a1 list -> 'a1 verdict **)

let check eqb required optional names =
  let stated = Stdlib.List.append required optional in
  (match unknown_names eqb stated names with
   | [] ->
     let unknown = [] in
     (match repeated_names eqb stated names with
      | [] ->
        (match missing_names eqb required names with
         | [] -> Exact
         | a :: l -> Mismatch (unknown, [], (a :: l)))
      | a :: l ->
        Mismatch (unknown, (a :: l), (missing_names eqb required names)))
   | a :: l ->
     Mismatch ((a :: l), (repeated_names eqb stated names),
       (missing_names eqb required names)))
