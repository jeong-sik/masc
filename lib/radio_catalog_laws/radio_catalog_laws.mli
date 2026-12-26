
val negb : bool -> bool

val length : 'a1 list -> int

val app : 'a1 list -> 'a1 list -> 'a1 list

module Nat :
 sig
 end

val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list

val flat_map : ('a1 -> 'a2 list) -> 'a1 list -> 'a2 list

val existsb : ('a1 -> bool) -> 'a1 list -> bool

val forallb : ('a1 -> bool) -> 'a1 list -> bool

val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list

type 'i details = { de_artist : string; de_title : string; de_seconds : 
                    int; de_channel : string option; de_tags : string list;
                    de_isrc : 'i option; de_album : string option;
                    de_year : int option; de_file : string option }

val newer : 'a1 option -> 'a1 option -> 'a1 option

val updated : bool -> 'a1 details -> 'a1 details -> 'a1 details

type source =
| Apple_music
| Spotify
| Youtube
| Soundcloud
| Vault
| Local

val same_source : source -> source -> bool

val is_file : source -> bool

type take = { tk_id : string; tk_source : source; tk_seconds : int;
              tk_pin : string option }

val named : string list -> take -> bool

val lasts : int -> take -> bool

val declared : take -> take list list -> take list

val linked : string list -> source list -> take list -> take list

val others : string list -> take -> take list list -> take list -> take list

val playable : string list -> (take -> bool) -> take -> bool

val with_source : source list -> take -> source list

val gather : (take -> bool) -> source list -> take list -> source list

val settled : take list -> take list list -> take list list

val own_ready : bool -> (take -> bool) -> take -> bool

val automatic :
  bool -> string list -> (take -> bool) -> take -> take list list -> take
  list -> source list

type outcome =
| Linked
| Alone
| Unanswered

val rests : outcome -> int

val ask_again : int -> outcome -> int -> bool

val looked_for : ('a1 -> bool) -> 'a1 list -> 'a1 list

type rank =
| Whole
| Every_word
| Words of int

val found_words : bool list -> int

val word_rank : bool list -> rank option

val rank_of : bool -> bool list -> rank option

val before : rank -> rank -> bool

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

val nearness_of : bool -> source -> uploader -> nearness

val distance : nearness -> int

val nearnesses : nearness list

val turns : source list

type 'x choice = { ch_song : 'x; ch_source : source; ch_near : nearness;
                   ch_played : bool; ch_automatic : bool }

val is_at : nearness -> 'a1 choice -> bool

val by_nearness : 'a1 choice list -> 'a1 choice list

val is_from : source -> 'a1 choice -> bool

val starts_at : nearness -> 'a1 choice list -> bool

val nearest_first : 'a1 choice list list -> 'a1 choice list list

val lines_of : 'a1 choice list -> 'a1 choice list list

val heads : 'a1 choice list list -> 'a1 choice list

val tails : 'a1 choice list list -> 'a1 choice list list

val in_rounds : 'a1 choice list -> 'a1 choice list list -> 'a1 choice list

val mixed : 'a1 choice list -> 'a1 choice list

val automatic_first : 'a1 choice list -> 'a1 choice list

val unplayed_first : 'a1 choice list -> 'a1 choice list

val typed_first : 'a1 choice list -> 'a1 choice list

val ranked : 'a1 choice list -> 'a1 choice list

val page :
  ('a1 choice -> bool) -> int -> int -> 'a1 choice list -> 'a1 choice list

val shown : ('a1 choice -> bool) -> int -> 'a1 choice list -> 'a1 choice list

val examined : 'a1 choice list -> 'a1 choice list

val can_be_heard : ('a1 choice -> bool) -> 'a1 choice -> bool

val shortlisted :
  ('a1 choice -> bool) -> int -> int -> int -> 'a1 choice list -> 'a1 choice
  list

val reserve_source : source -> bool

val may_announce : source -> bool -> bool -> bool -> bool

val seed_reference :
  'a1 option -> 'a1 option -> 'a1 option -> 'a1 option -> 'a1 option -> 'a1
  option -> 'a1 option

val seed_source : source option -> source -> bool
