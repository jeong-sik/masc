
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

(** val length : 'a1 list -> int **)

let length x =
  let rec length0 = function
  | [] -> 0
  | _ :: l' -> Stdlib.Int.succ (length0 l')
  in length0 x

(** val app : 'a1 list -> 'a1 list -> 'a1 list **)

let app x =
  let rec app0 l m =
    match l with
    | [] -> m
    | a :: l1 -> a :: (app0 l1 m)
  in app0 x

module Nat =
 struct
 end

(** val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list **)

let map f =
  let rec map0 = function
  | [] -> []
  | a :: l0 -> (f a) :: (map0 l0)
  in map0

(** val flat_map : ('a1 -> 'a2 list) -> 'a1 list -> 'a2 list **)

let flat_map f =
  let rec flat_map0 = function
  | [] -> []
  | x :: l0 -> app (f x) (flat_map0 l0)
  in flat_map0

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

(** val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list **)

let filter f =
  let rec filter0 = function
  | [] -> []
  | x :: l0 -> if f x then x :: (filter0 l0) else filter0 l0
  in filter0

type 'i details = { de_artist : string; de_title : string; de_seconds : 
                    int; de_channel : string option; de_tags : string list;
                    de_isrc : 'i option; de_album : string option;
                    de_year : int option; de_file : string option }

(** val newer : 'a1 option -> 'a1 option -> 'a1 option **)

let newer said known =
  match said with
  | Some _ -> said
  | None -> known

(** val updated : bool -> 'a1 details -> 'a1 details -> 'a1 details **)

let updated in_use known said =
  if in_use
  then known
  else { de_artist = said.de_artist; de_title = said.de_title; de_seconds =
         said.de_seconds; de_channel =
         (newer said.de_channel known.de_channel); de_tags =
         (match said.de_tags with
          | [] -> known.de_tags
          | _ :: _ -> said.de_tags);
         de_isrc = (newer said.de_isrc known.de_isrc); de_album =
         (newer said.de_album known.de_album); de_year =
         (newer said.de_year known.de_year); de_file =
         (newer said.de_file known.de_file) }

type source =
| Apple_music
| Spotify
| Youtube
| Soundcloud
| Vault
| Local

(** val same_source : source -> source -> bool **)

let same_source a b =
  match a with
  | Apple_music ->
    (match b with
     | Apple_music -> true
     | Spotify -> false
     | Youtube -> false
     | Soundcloud -> false
     | Vault -> false
     | Local -> false)
  | Spotify ->
    (match b with
     | Apple_music -> false
     | Spotify -> true
     | Youtube -> false
     | Soundcloud -> false
     | Vault -> false
     | Local -> false)
  | Youtube ->
    (match b with
     | Apple_music -> false
     | Spotify -> false
     | Youtube -> true
     | Soundcloud -> false
     | Vault -> false
     | Local -> false)
  | Soundcloud ->
    (match b with
     | Apple_music -> false
     | Spotify -> false
     | Youtube -> false
     | Soundcloud -> true
     | Vault -> false
     | Local -> false)
  | Vault ->
    (match b with
     | Apple_music -> false
     | Spotify -> false
     | Youtube -> false
     | Soundcloud -> false
     | Vault -> true
     | Local -> false)
  | Local ->
    (match b with
     | Apple_music -> false
     | Spotify -> false
     | Youtube -> false
     | Soundcloud -> false
     | Vault -> false
     | Local -> true)

(** val is_file : source -> bool **)

let is_file = function
| Apple_music -> false
| Spotify -> false
| Youtube -> false
| Soundcloud -> false
| Vault -> true
| Local -> true

type take = { tk_id : string; tk_source : source; tk_seconds : int;
              tk_pin : string option }

(** val named : string list -> take -> bool **)

let named ids m =
  existsb ((=) m.tk_id) ids

(** val lasts : int -> take -> bool **)

let lasts seconds m =
  (=) m.tk_seconds seconds

(** val declared : take -> take list list -> take list **)

let declared song groups =
  flat_map (fun g ->
    if existsb (fun m ->
         (&&) ((=) m.tk_id song.tk_id) (lasts song.tk_seconds m)) g
    then filter (lasts song.tk_seconds) g
    else []) groups

(** val linked : string list -> source list -> take list -> take list **)

let rec linked out have = function
| [] -> []
| m :: rest ->
  if (||) ((||) (named out m) (is_file m.tk_source))
       (existsb (same_source m.tk_source) have)
  then linked out have rest
  else m :: (linked out (m.tk_source :: have) rest)

(** val others :
    string list -> take -> take list list -> take list -> take list **)

let others gone song groups siblings =
  let out = song.tk_id :: gone in
  let chosen = filter (fun m -> negb (named out m)) (declared song groups) in
  app chosen
    (linked out (song.tk_source :: (map (fun t -> t.tk_source) chosen))
      siblings)

(** val playable : string list -> (take -> bool) -> take -> bool **)

let playable gone ready m =
  match m.tk_source with
  | Apple_music -> false
  | Spotify -> false
  | Youtube -> negb (named gone m)
  | Soundcloud -> false
  | Vault -> ready m
  | Local -> ready m

(** val with_source : source list -> take -> source list **)

let with_source found m =
  if existsb (same_source m.tk_source) found
  then found
  else app found (m.tk_source :: [])

(** val gather : (take -> bool) -> source list -> take list -> source list **)

let rec gather can found = function
| [] -> found
| m :: rest -> gather can (if can m then with_source found m else found) rest

(** val settled : take list -> take list list -> take list list **)

let settled asked groups =
  map
    (filter (fun m ->
      forallb (fun p ->
        (||) (negb ((=) p.tk_id m.tk_id)) (lasts m.tk_seconds p)) asked))
    groups

(** val own_ready : bool -> (take -> bool) -> take -> bool **)

let own_ready ordering ready m =
  (||) ((&&) ordering (match m.tk_pin with
                       | Some _ -> false
                       | None -> true))
    (ready m)

(** val automatic :
    bool -> string list -> (take -> bool) -> take -> take list list -> take
    list -> source list **)

let automatic ordering gone ready song groups siblings =
  gather (fun m ->
    (&&) (same_source m.tk_source Youtube) (playable gone ready m))
    (gather (playable gone ready)
      (if playable gone (own_ready ordering ready) song
       then song.tk_source :: []
       else [])
      (declared song groups))
    siblings

type outcome =
| Linked
| Alone
| Unanswered

(** val rests : outcome -> int **)

let rests = function
| Linked ->
  ( * ) (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    0)))) (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ
    0))))))))))))))))))))))))
| Alone ->
  Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ 0)))
| Unanswered -> Stdlib.Int.succ 0

(** val ask_again : int -> outcome -> int -> bool **)

let ask_again quarter o age =
  (<=) (( * ) (rests o) quarter) age

(** val looked_for : ('a1 -> bool) -> 'a1 list -> 'a1 list **)

let looked_for says words =
  match filter says words with
  | [] -> words
  | w :: ws -> w :: ws

type rank =
| Whole
| Every_word
| Words of int

(** val found_words : bool list -> int **)

let found_words hits =
  length (filter (fun hit -> hit) hits)

(** val word_rank : bool list -> rank option **)

let word_rank hits =
  if (=) (found_words hits) 0
  then None
  else if (=) (found_words hits) (length hits)
       then Some Every_word
       else if (<=) (length hits)
                 (( * ) (Stdlib.Int.succ (Stdlib.Int.succ 0))
                   (found_words hits))
            then Some (Words (found_words hits))
            else None

(** val rank_of : bool -> bool list -> rank option **)

let rank_of whole hits =
  if whole then Some Whole else word_rank hits

(** val before : rank -> rank -> bool **)

let before a b =
  match a with
  | Whole ->
    (match b with
     | Whole -> false
     | Every_word -> true
     | Words _ -> true)
  | Every_word ->
    (match b with
     | Whole -> false
     | Every_word -> false
     | Words _ -> true)
  | Words m ->
    (match b with
     | Whole -> false
     | Every_word -> false
     | Words n -> (<) n m)

type uploader =
| Topic
| Artist
| Somebody

type nearness =
| Own
| Of_the_topic
| Of_the_artist
| Named
| Loose

(** val nearness_of : bool -> source -> uploader -> nearness **)

let nearness_of typed s account =
  if typed
  then (match s with
        | Apple_music -> Named
        | Spotify -> Named
        | Youtube ->
          (match account with
           | Topic -> Of_the_topic
           | Artist -> Of_the_artist
           | Somebody -> Named)
        | Soundcloud -> Named
        | Vault -> Own
        | Local -> Own)
  else Loose

(** val distance : nearness -> int **)

let distance = function
| Own -> 0
| Of_the_topic -> Stdlib.Int.succ 0
| Of_the_artist -> Stdlib.Int.succ (Stdlib.Int.succ 0)
| Named -> Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ 0))
| Loose ->
  Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ (Stdlib.Int.succ 0)))

(** val nearnesses : nearness list **)

let nearnesses =
  Own :: (Of_the_topic :: (Of_the_artist :: (Named :: (Loose :: []))))

(** val turns : source list **)

let turns =
  Spotify :: (Apple_music :: (Youtube :: (Soundcloud :: (Vault :: (Local :: [])))))

type 'x choice = { ch_song : 'x; ch_source : source; ch_near : nearness;
                   ch_played : bool; ch_automatic : bool }

(** val is_at : nearness -> 'a1 choice -> bool **)

let is_at n c =
  (=) (distance c.ch_near) (distance n)

(** val by_nearness : 'a1 choice list -> 'a1 choice list **)

let by_nearness songs =
  flat_map (fun n -> filter (is_at n) songs) nearnesses

(** val is_from : source -> 'a1 choice -> bool **)

let is_from s c =
  same_source c.ch_source s

(** val starts_at : nearness -> 'a1 choice list -> bool **)

let starts_at n = function
| [] -> false
| c :: _ -> is_at n c

(** val nearest_first : 'a1 choice list list -> 'a1 choice list list **)

let nearest_first lines =
  flat_map (fun n -> filter (starts_at n) lines) nearnesses

(** val lines_of : 'a1 choice list -> 'a1 choice list list **)

let lines_of songs =
  nearest_first (map (fun s -> filter (is_from s) (by_nearness songs)) turns)

(** val heads : 'a1 choice list list -> 'a1 choice list **)

let heads lines =
  let rec heads0 = function
  | [] -> []
  | line :: rest ->
    (match line with
     | [] -> heads0 rest
     | c :: _ -> c :: (heads0 rest))
  in heads0 lines

(** val tails : 'a1 choice list list -> 'a1 choice list list **)

let tails lines =
  let rec tails0 = function
  | [] -> []
  | line :: rest ->
    (match line with
     | [] -> tails0 rest
     | _ :: more -> more :: (tails0 rest))
  in tails0 lines

(** val in_rounds :
    'a1 choice list -> 'a1 choice list list -> 'a1 choice list **)

let in_rounds rounds =
  let rec in_rounds0 rounds0 lines =
    match rounds0 with
    | [] -> []
    | _ :: more -> app (heads lines) (in_rounds0 more (tails lines))
  in in_rounds0 rounds

(** val mixed : 'a1 choice list -> 'a1 choice list **)

let mixed songs =
  in_rounds songs (lines_of songs)

(** val automatic_first : 'a1 choice list -> 'a1 choice list **)

let automatic_first songs =
  app (filter (fun c -> c.ch_automatic) songs)
    (filter (fun c -> negb c.ch_automatic) songs)

(** val unplayed_first : 'a1 choice list -> 'a1 choice list **)

let unplayed_first songs =
  app (filter (fun c -> negb c.ch_played) songs)
    (filter (fun c -> c.ch_played) songs)

(** val typed_first : 'a1 choice list -> 'a1 choice list **)

let typed_first songs =
  app
    (automatic_first (mixed (filter (fun c -> negb (is_at Loose c)) songs)))
    (automatic_first (mixed (filter (is_at Loose) songs)))

(** val ranked : 'a1 choice list -> 'a1 choice list **)

let ranked songs =
  app (typed_first (filter (fun c -> negb c.ch_played) songs))
    (typed_first (filter (fun c -> c.ch_played) songs))

(** val page :
    ('a1 choice -> bool) -> int -> int -> 'a1 choice list -> 'a1 choice list **)

let page saved =
  let rec page0 saved0 most taken = function
  | [] -> []
  | c :: more ->
    if saved0 c
    then c :: (page0 saved0 most taken more)
    else if (<=) most taken
         then page0 saved0 most taken more
         else c :: (page0 saved0 most (Stdlib.Int.succ taken) more)
  in page0 saved

(** val shown :
    ('a1 choice -> bool) -> int -> 'a1 choice list -> 'a1 choice list **)

let shown saved most songs =
  page saved most (length (filter saved songs)) songs

(** val examined : 'a1 choice list -> 'a1 choice list **)

let examined songs =
  unplayed_first (by_nearness (automatic_first songs))

(** val can_be_heard : ('a1 choice -> bool) -> 'a1 choice -> bool **)

let can_be_heard ready c =
  (||) (negb (is_file c.ch_source)) (ready c)

(** val shortlisted :
    ('a1 choice -> bool) -> int -> int -> int -> 'a1 choice list -> 'a1
    choice list **)

let shortlisted ready =
  let rec shortlisted0 ready0 enough most taken = function
  | [] -> []
  | c :: more ->
    if (<=) most taken
    then []
    else if (&&) ((<=) enough taken) (is_at Loose c)
         then []
         else if can_be_heard ready0 c
              then c :: (shortlisted0 ready0 enough most (Stdlib.Int.succ
                          taken) more)
              else shortlisted0 ready0 enough most taken more
  in shortlisted0 ready

(** val reserve_source : source -> bool **)

let reserve_source = function
| Apple_music -> true
| Spotify -> true
| Youtube -> true
| Soundcloud -> false
| Vault -> false
| Local -> false

(** val may_announce : source -> bool -> bool -> bool -> bool **)

let may_announce s blocked automatic_only video =
  (&&) ((&&) (reserve_source s) (negb blocked))
    ((||) (negb automatic_only) video)

(** val seed_reference :
    'a1 option -> 'a1 option -> 'a1 option -> 'a1 option -> 'a1 option -> 'a1
    option -> 'a1 option **)

let seed_reference spotify apple soundcloud id url video =
  newer spotify (newer apple (newer soundcloud (newer id (newer url video))))

(** val seed_source : source option -> source -> bool **)

let seed_source declared0 actual =
  (&&) (negb (same_source actual Local))
    (match declared0 with
     | Some named0 -> same_source named0 actual
     | None -> true)
