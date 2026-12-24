
type ('a, 'b) sum =
| Inl of 'a
| Inr of 'b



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

(** val find : ('a1 -> bool) -> 'a1 list -> 'a1 option **)

let find f =
  let rec find0 = function
  | [] -> None
  | x :: tl -> if f x then Some x else find0 tl
  in find0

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

(** val names : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> bool **)

let names same_id one these =
  existsb (same_id one) these

(** val names_twice : ('a1 -> 'a1 -> bool) -> 'a1 list -> bool **)

let names_twice same_id =
  let rec names_twice0 = function
  | [] -> false
  | one :: rest -> (||) (names same_id one rest) (names_twice0 rest)
  in names_twice0

(** val fault_of_the_way :
    ('a2 -> 'a2 -> bool) -> ('a1 -> bool) -> ('a1, 'a2, 'a3, 'a4) draft ->
    ('a3, 'a4) fault option **)

let fault_of_the_way same_id is_blank one =
  let has_key =
    match one.choices with
    | [] -> Some Fewer_than_two_choices
    | _ :: l ->
      (match l with
       | [] -> Some Fewer_than_two_choices
       | _ :: _ ->
         (match one.points with
          | [] ->
            (match one.key with
             | [] -> Some No_key
             | _ :: _ ->
               if forallb (fun which -> names same_id which one.choices)
                    one.key
               then if names_twice same_id one.key
                    then Some Key_names_one_twice
                    else None
               else Some Key_is_not_a_choice)
          | _ :: _ -> Some Choices_with_points))
  in
  (match one.way_to_answer with
   | One_choice ->
     (match has_key with
      | Some why -> Some why
      | None ->
        (match one.key with
         | [] -> Some One_choice_with_more_keys
         | _ :: l ->
           (match l with
            | [] -> None
            | _ :: _ -> Some One_choice_with_more_keys)))
   | Some_choices -> has_key
   | In_words ->
     (match one.choices with
      | [] ->
        (match one.key with
         | [] ->
           (match one.points with
            | [] -> Some Words_without_points
            | _ :: _ ->
              if existsb is_blank one.points
              then Some Words_without_points
              else None)
         | _ :: _ -> Some Words_with_choices)
      | _ :: _ -> Some Words_with_choices))

(** val sources_for :
    ('a1 -> bool) -> ('a1 -> 'a3 option) -> ('a3 -> 'a1 -> bool) -> ('a3 ->
    'a1 -> 'a4) -> ('a1 -> 'a4 -> bool) -> 'a4 list -> 'a1 list -> ('a4 list,
    ('a1, 'a2) fault) sum **)

let sources_for quotes_nothing record_of holds taken_from is_the_same =
  let rec sources_for0 before = function
  | [] -> Inl []
  | one :: rest ->
    let found =
      if quotes_nothing one
      then Inr (Blank_quote one)
      else (match record_of one with
            | Some from ->
              if holds from one
              then Inl (taken_from from one)
              else Inr (Not_in_the_record one)
            | None ->
              (match find (is_the_same one) before with
               | Some again -> Inl again
               | None -> Inr (Never_read one)))
    in
    (match found with
     | Inl first ->
       (match sources_for0 before rest with
        | Inl others -> Inl (first :: others)
        | Inr why -> Inr why)
     | Inr why -> Inr why)
  in sources_for0

(** val check :
    ('a2 -> 'a2 -> bool) -> ('a1 -> bool) -> ('a3 -> bool) -> ('a3 -> 'a5
    option) -> ('a5 -> 'a3 -> bool) -> ('a5 -> 'a3 -> 'a6) -> ('a3 -> 'a6 ->
    bool) -> ('a4 -> 'a6 list option) -> ('a1, 'a2, 'a3, 'a4) draft -> ('a6,
    'a3, 'a4) checked **)

let check same_id is_blank quotes_nothing record_of holds taken_from is_the_same sources_of one =
  if names_twice same_id one.choices
  then Unfit Choices_share_an_id
  else if existsb is_blank one.words
       then Unfit Something_is_blank
       else (match fault_of_the_way same_id is_blank one with
             | Some why -> Unfit why
             | None ->
               let before =
                 match one.asks_again with
                 | Some which ->
                   (match sources_of which with
                    | Some them -> Inl them
                    | None -> Inr (Asks_again_what_is_not_there which))
                 | None -> Inl []
               in
               (match before with
                | Inl before0 ->
                  (match sources_for quotes_nothing record_of holds
                           taken_from is_the_same before0 one.quotes with
                   | Inl them -> Fit them
                   | Inr why -> Unfit why)
                | Inr why -> Unfit why))
