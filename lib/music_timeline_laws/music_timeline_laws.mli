
val fst : ('a1 * 'a2) -> 'a1



val add : int -> int -> int

val mul : int -> int -> int

val sub : int -> int -> int

module Nat :
 sig
  val ltb : int -> int -> bool

  val div2 : int -> int
 end

val rev_append : 'a1 list -> 'a1 list -> 'a1 list

val full_speed : int

type 'lane plan = { time : ('lane -> int -> int); count : ('lane -> int);
                    goal : ('lane -> int);
                    onward : ('lane -> ('lane * int) option); speed : 
                    int }

type 'lane place = { on : 'lane; whole : int; part : int; waiting : bool;
                     next : int }

type 'lane piece = { offset : int; from_lane : 'lane; first : int; last : int }

val scan : (int -> int) -> int -> int -> int -> int

val search : (int -> int) -> int -> int -> int -> int -> int

val first_from : 'a1 plan -> 'a1 -> int -> int

val due : 'a1 plan -> 'a1 place -> int

val push : int -> 'a1 place -> int -> 'a1 piece list -> 'a1 piece list

val arrive : 'a1 plan -> 'a1 -> int -> 'a1 place option

val divide : int -> int -> int -> int * int

val glide : 'a1 plan -> 'a1 place -> int -> int -> 'a1 place

val stop : 'a1 plan -> 'a1 -> int -> int

val frames_to : int -> int -> int -> int

val advance :
  'a1 plan -> int -> int -> int -> 'a1 place -> 'a1 piece list -> 'a1 piece
  list * 'a1 place option

val play : 'a1 plan -> int -> 'a1 place -> 'a1 piece list * 'a1 place option

val start_at : 'a1 plan -> 'a1 -> int -> 'a1 place

val resume : 'a1 plan -> 'a1 place -> 'a1 place option

type lane =
| Count_in
| Song

type line = { line_time : (int -> int); line_count : int; line_end : int }

type request = { song : line; count_in : line; loop : (int * int) option;
                 asked_speed : int }

val start_of : request -> int -> int

val plan_of : request -> int -> lane plan

val in_order : (int -> int) -> int -> int -> bool

val line_ok : int -> line -> bool

val request_ok : int -> request -> bool

val opening : request -> int -> lane place

val behind : request -> int -> lane place -> int
