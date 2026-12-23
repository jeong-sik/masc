
val existsb : ('a1 -> bool) -> 'a1 list -> bool

type purpose =
| Look
| Act

type meth =
| Get
| Post
| Other

val asks_to : meth -> purpose option

type caller = { path : string; host : string list; origin : string list;
                site : string list; mode : string list;
                destination : string list; user : string list }

val only : string -> string list -> bool

val followed_link : purpose -> caller -> bool

val own_page : string -> purpose -> caller -> bool

val asks_here : string -> purpose -> caller -> bool

val answered : string list -> purpose -> caller -> bool
