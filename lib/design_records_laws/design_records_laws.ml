
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

type comparison =
| Eq
| Lt
| Gt

module Nat =
 struct
 end

module Pos =
 struct
 end

module Z =
 struct
 end

type numbered =
| Already of int
| Next of int

(** val number :
    ('a1 -> 'a1 -> bool) -> int -> (int * 'a1) list -> 'a1 -> numbered **)

let number same =
  let rec number0 used drafts asked =
    match drafts with
    | [] -> Next (Stdlib.Int.succ used)
    | p :: rest ->
      let (draft, made_by) = p in
      if same made_by asked
      then Already draft
      else number0 (Stdlib.Int.max used draft) rest asked
  in number0

type share = { parts : int; whole : int }

(** val too_large : int **)

let too_large =
  ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p) ((fun p->2*p)
    ((fun p->2*p) 1)))))))))))))))))))))))))))))))

(** val fits : share -> bool **)

let fits one =
  (&&)
    ((&&) ((&&) ((<=) 0 one.parts) ((<) one.parts too_large))
      ((<=) 1 one.whole))
    ((<) one.whole too_large)

(** val at_most : share -> share -> bool **)

let at_most one other =
  (<=) (( * ) one.parts other.whole) (( * ) other.parts one.whole)

type verdict =
| Kept
| Broken of int list
| Not_measured
| Not_comparable

(** val inside : share option -> share option -> share -> bool **)

let inside low high reading =
  (&&) (match low with
        | Some least -> at_most least reading
        | None -> true)
    (match high with
     | Some most -> at_most reading most
     | None -> true)

(** val places_outside :
    share option -> share option -> int -> share list -> int list **)

let rec places_outside low high place = function
| [] -> []
| one :: rest ->
  if inside low high one
  then places_outside low high (Stdlib.Int.succ place) rest
  else place :: (places_outside low high (Stdlib.Int.succ place) rest)

(** val bounds_fit : share option -> share option -> bool **)

let bounds_fit low high =
  match low with
  | Some least ->
    (match high with
     | Some most -> (&&) (fits least) (fits most)
     | None -> fits least)
  | None -> (match high with
             | Some most -> fits most
             | None -> false)

(** val held : share option -> share option -> share list -> verdict **)

let held low high readings =
  if (&&) (bounds_fit low high) (Stdlib.List.for_all fits readings)
  then (match readings with
        | [] -> Not_measured
        | _ :: _ ->
          (match places_outside low high 0 readings with
           | [] -> Kept
           | first :: others -> Broken (first :: others)))
  else Not_comparable

type release_kind =
| First
| Same
| Patch
| Minor
| Major

type version = { major : int; minor : int; patch : int }

(** val next : version option -> release_kind -> version option **)

let next last how =
  match last with
  | Some before ->
    (match how with
     | First ->
       Some { major = (Stdlib.Int.succ before.major); minor = 0; patch = 0 }
     | Same -> None
     | Patch ->
       Some { major = before.major; minor = before.minor; patch =
         (Stdlib.Int.succ before.patch) }
     | Minor ->
       Some { major = before.major; minor = (Stdlib.Int.succ before.minor);
         patch = 0 }
     | Major ->
       Some { major = (Stdlib.Int.succ before.major); minor = 0; patch = 0 })
  | None ->
    (match how with
     | First -> Some { major = (Stdlib.Int.succ 0); minor = 0; patch = 0 }
     | Same -> None
     | Patch -> Some { major = (Stdlib.Int.succ 0); minor = 0; patch = 0 }
     | Minor -> Some { major = (Stdlib.Int.succ 0); minor = 0; patch = 0 }
     | Major -> Some { major = (Stdlib.Int.succ 0); minor = 0; patch = 0 })

type thing =
| A_name
| A_promise
| A_part
| A_page
| A_choice

type ('key, 'text) piece = { what : thing; called : 'key; says : 'text }

(** val same_thing : thing -> thing -> bool **)

let same_thing one other =
  match one with
  | A_name ->
    (match other with
     | A_name -> true
     | A_promise -> false
     | A_part -> false
     | A_page -> false
     | A_choice -> false)
  | A_promise ->
    (match other with
     | A_name -> false
     | A_promise -> true
     | A_part -> false
     | A_page -> false
     | A_choice -> false)
  | A_part ->
    (match other with
     | A_name -> false
     | A_promise -> false
     | A_part -> true
     | A_page -> false
     | A_choice -> false)
  | A_page ->
    (match other with
     | A_name -> false
     | A_promise -> false
     | A_part -> false
     | A_page -> true
     | A_choice -> false)
  | A_choice ->
    (match other with
     | A_name -> false
     | A_promise -> false
     | A_part -> false
     | A_page -> false
     | A_choice -> true)

(** val same_piece :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) piece -> ('a1, 'a2) piece -> bool **)

let same_piece same_key one other =
  (&&) (same_thing one.what other.what) (same_key one.called other.called)

(** val is_there :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) piece list -> ('a1, 'a2) piece -> bool **)

let is_there same_key pieces one =
  Stdlib.List.exists (same_piece same_key one) pieces

(** val reads_the_same :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) piece list ->
    ('a1, 'a2) piece -> bool **)

let reads_the_same same_key same_text pieces one =
  Stdlib.List.exists (fun other ->
    (&&) (same_piece same_key one other) (same_text one.says other.says))
    pieces

(** val is_missed :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) piece list ->
    ('a1, 'a2) piece -> bool **)

let is_missed same_key same_text now one =
  match one.what with
  | A_name -> negb (is_there same_key now one)
  | A_promise -> negb (reads_the_same same_key same_text now one)
  | A_part -> negb (is_there same_key now one)
  | A_page -> false
  | A_choice -> false

(** val asks_for_more :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) piece list ->
    ('a1, 'a2) piece -> bool **)

let asks_for_more same_key same_text last one =
  match one.what with
  | A_name -> false
  | A_promise -> negb (reads_the_same same_key same_text last one)
  | A_part -> false
  | A_page -> false
  | A_choice -> false

(** val is_new :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) piece list -> ('a1, 'a2) piece -> bool **)

let is_new same_key last one =
  match one.what with
  | A_name -> negb (is_there same_key last one)
  | A_promise -> false
  | A_part -> negb (is_there same_key last one)
  | A_page -> false
  | A_choice -> false

(** val holds_the_same :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) piece list ->
    ('a1, 'a2) piece list -> bool **)

let holds_the_same same_key same_text last now =
  (&&) (Stdlib.List.for_all (reads_the_same same_key same_text now) last)
    (Stdlib.List.for_all (reads_the_same same_key same_text last) now)

(** val breaks :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) piece list ->
    ('a1, 'a2) piece list -> bool **)

let breaks same_key same_text last now =
  (||) (Stdlib.List.exists (is_missed same_key same_text now) last)
    (Stdlib.List.exists (asks_for_more same_key same_text last) now)

(** val adds :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) piece list -> ('a1, 'a2) piece list ->
    bool **)

let adds same_key last now =
  Stdlib.List.exists (is_new same_key last) now

(** val kind :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) piece list
    option -> ('a1, 'a2) piece list -> release_kind **)

let kind same_key same_text last now =
  match last with
  | Some last0 ->
    if holds_the_same same_key same_text last0 now
    then Same
    else if breaks same_key same_text last0 now
         then Major
         else if adds same_key last0 now then Minor else Patch
  | None -> First
