
(** val existsb : ('a1 -> bool) -> 'a1 list -> bool **)

let existsb f =
  let rec existsb0 = function
  | [] -> false
  | a :: l0 -> (||) (f a) (existsb0 l0)
  in existsb0

type purpose =
| Look
| Act

type meth =
| Get
| Post
| Other

(** val asks_to : meth -> purpose option **)

let asks_to = function
| Get -> Some Look
| Post -> Some Act
| Other -> None

type caller = { path : string; host : string list; origin : string list;
                site : string list; mode : string list;
                destination : string list; user : string list }

(** val only : string -> string list -> bool **)

let only value = function
| [] -> false
| one :: rest -> (match rest with
                  | [] -> (=) one value
                  | _ :: _ -> false)

(** val followed_link : purpose -> caller -> bool **)

let followed_link why c =
  match why with
  | Look ->
    (&&)
      ((&&) ((&&) ((=) c.path "/") (only "navigate" c.mode))
        (only "document" c.destination))
      (only "?1" c.user)
  | Act -> false

(** val own_page : string -> purpose -> caller -> bool **)

let own_page server why c =
  (&&)
    (match c.origin with
     | [] -> (match why with
              | Look -> true
              | Act -> false)
     | _ :: _ -> only ((^) "http://" server) c.origin)
    (match c.site with
     | [] -> true
     | _ :: _ -> (||) (only "none" c.site) (only "same-origin" c.site))

(** val asks_here : string -> purpose -> caller -> bool **)

let asks_here server why c =
  (&&) (only server c.host)
    ((||) (followed_link why c) (own_page server why c))

(** val answered : string list -> purpose -> caller -> bool **)

let answered names why c =
  existsb (fun server -> asks_here server why c) names
