
type ('a, 'b) sum =
| Inl of 'a
| Inr of 'b



val existsb : ('a1 -> bool) -> 'a1 list -> bool

val forallb : ('a1 -> bool) -> 'a1 list -> bool

val find : ('a1 -> bool) -> 'a1 list -> 'a1 option

type way =
| One_choice
| Some_choices
| In_words

type ('text, 'id, 'cite, 'item) draft = { words : 'text list;
                                          way_to_answer : way;
                                          choices : 'id list; key : 'id list;
                                          points : 'text list;
                                          quotes : 'cite list;
                                          asks_again : 'item option }

type ('cite, 'item) fault =
| Choices_share_an_id
| Something_is_blank
| Words_with_choices
| Words_without_points
| Fewer_than_two_choices
| Choices_with_points
| No_key
| Key_is_not_a_choice
| Key_names_one_twice
| One_choice_with_more_keys
| Asks_again_what_is_not_there of 'item
| Blank_quote of 'cite
| Not_in_the_record of 'cite
| Never_read of 'cite

type ('source, 'cite, 'item) checked =
| Fit of 'source list
| Unfit of ('cite, 'item) fault

val names : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> bool

val names_twice : ('a1 -> 'a1 -> bool) -> 'a1 list -> bool

val fault_of_the_way :
  ('a2 -> 'a2 -> bool) -> ('a1 -> bool) -> ('a1, 'a2, 'a3, 'a4) draft ->
  ('a3, 'a4) fault option

val sources_for :
  ('a1 -> bool) -> ('a1 -> 'a3 option) -> ('a3 -> 'a1 -> bool) -> ('a3 -> 'a1
  -> 'a4) -> ('a1 -> 'a4 -> bool) -> 'a4 list -> 'a1 list -> ('a4 list, ('a1,
  'a2) fault) sum

val check :
  ('a2 -> 'a2 -> bool) -> ('a1 -> bool) -> ('a3 -> bool) -> ('a3 -> 'a5
  option) -> ('a5 -> 'a3 -> bool) -> ('a5 -> 'a3 -> 'a6) -> ('a3 -> 'a6 ->
  bool) -> ('a4 -> 'a6 list option) -> ('a1, 'a2, 'a3, 'a4) draft -> ('a6,
  'a3, 'a4) checked
