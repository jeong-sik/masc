
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



(** val existsb : ('a1 -> bool) -> 'a1 list -> bool **)

let existsb f =
  let rec existsb0 = function
  | [] -> false
  | a :: l0 -> (||) (f a) (existsb0 l0)
  in existsb0

(** val forallb : ('a1 -> bool) -> 'a1 list -> bool **)

let forallb f =
  let rec forallb0 = function
  | [] -> true
  | a :: l0 -> (&&) (f a) (forallb0 l0)
  in forallb0

(** val visible : bool -> ('a1 -> bool) -> 'a1 list -> bool **)

let visible complete readable members = match members with
| [] -> false
| _ :: _ -> (&&) complete (forallb readable members)

(** val uncovered : ('a1 -> bool) -> ('a1 -> bool) -> 'a1 list -> bool **)

let uncovered known covered live =
  existsb (fun k -> (&&) (known k) (negb (covered k))) live

(** val needed :
    bool -> bool -> ('a1 -> bool) -> ('a1 -> bool) -> 'a1 list -> bool **)

let needed changed reconsider known covered live =
  (||) ((||) changed reconsider) (uncovered known covered live)
