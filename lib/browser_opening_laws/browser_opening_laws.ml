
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

(** val filter : ('a1 -> bool) -> 'a1 list -> 'a1 list **)

let filter f =
  let rec filter0 = function
  | [] -> []
  | x :: l0 -> if f x then x :: (filter0 l0) else filter0 l0
  in filter0

(** val find : ('a1 -> bool) -> 'a1 list -> 'a1 option **)

let find f =
  let rec find0 = function
  | [] -> None
  | x :: tl -> if f x then Some x else find0 tl
  in find0

type ('connection, 'reason) standing =
| Serving of 'connection
| Coming_up
| Recovering of 'reason
| Ended of 'reason
| Leaving
| Removed

type ('id, 'connection, 'reason, 'name, 'profile) installation = { itself : 
                                                                   'id;
                                                                   opened_by_a_caller : 
                                                                   bool;
                                                                   can_be_read : 
                                                                   bool;
                                                                   serves_nobody : 
                                                                   bool;
                                                                   stands : 
                                                                   ('connection,
                                                                   'reason)
                                                                   standing;
                                                                   space : 
                                                                   ('name * 'profile)
                                                                   option }

type ('id, 'reason, 'profile) refusal =
| Of_another_caller of 'id
| In_another_profile of 'id * 'profile
| Operators_serves_nobody of 'id
| Operators_has_ended of 'id * 'reason
| Operators_is_leaving of 'id
| One_has_failed of 'id * 'reason
| No_package
| No_profile_is_known
| Several_profiles of 'profile list

type ('id, 'reason, 'profile) decision =
| Wait_for of 'id
| Wait_until_gone of 'id
| Stop_first of 'id * bool
| Start_with of 'id * 'profile
| Refuse of ('id, 'reason, 'profile) refusal

(** val is_here : ('a1, 'a2, 'a3, 'a4, 'a5) installation -> bool **)

let is_here one =
  match one.stands with
  | Serving _ -> true
  | Coming_up -> true
  | Recovering _ -> true
  | Ended _ -> true
  | Leaving -> true
  | Removed -> false

(** val is_running : ('a1, 'a2, 'a3, 'a4, 'a5) installation -> bool **)

let is_running one =
  match one.stands with
  | Serving _ -> true
  | Coming_up -> true
  | Recovering _ -> true
  | Ended _ -> false
  | Leaving -> false
  | Removed -> false

(** val end_of : ('a1, 'a2, 'a3, 'a4, 'a5) installation -> 'a3 option **)

let end_of one =
  match one.stands with
  | Serving _ -> None
  | Coming_up -> None
  | Recovering _ -> None
  | Ended why -> Some why
  | Leaving -> None
  | Removed -> None

(** val bears :
    ('a4 -> 'a4 -> bool) -> 'a4 -> ('a1, 'a2, 'a3, 'a4, 'a5) installation ->
    bool **)

let bears same_name wanted one =
  match one.space with
  | Some p -> let (its, _) = p in same_name its wanted
  | None -> false

(** val is_left_over : ('a1, 'a2, 'a3, 'a4, 'a5) installation -> bool **)

let is_left_over one =
  (&&) ((&&) one.opened_by_a_caller one.can_be_read)
    (match end_of one with
     | Some _ -> true
     | None -> false)

(** val is_the_operators : ('a1, 'a2, 'a3, 'a4, 'a5) installation -> bool **)

let is_the_operators one =
  (&&) (negb one.opened_by_a_caller) one.can_be_read

(** val may_lend : ('a1, 'a2, 'a3, 'a4, 'a5) installation -> bool **)

let may_lend one =
  (&&) (is_the_operators one) (is_running one)

(** val failed_one :
    ('a1, 'a2, 'a3, 'a4, 'a5) installation list -> ('a1 * 'a3) option **)

let failed_one these =
  let rec failed_one0 = function
  | [] -> None
  | one :: rest ->
    if is_the_operators one
    then (match end_of one with
          | Some why -> Some (one.itself, why)
          | None -> failed_one0 rest)
    else failed_one0 rest
  in failed_one0 these

(** val profiles_of :
    ('a5 -> 'a5 -> bool) -> ('a1, 'a2, 'a3, 'a4, 'a5) installation list ->
    'a5 list **)

let profiles_of same_profile =
  let rec profiles_of0 = function
  | [] -> []
  | one :: rest ->
    (match one.space with
     | Some p ->
       let (_, its) = p in
       let others = profiles_of0 rest in
       if existsb (same_profile its) others then others else its :: others
     | None -> profiles_of0 rest)
  in profiles_of0

(** val start :
    ('a5 -> 'a5 -> bool) -> 'a5 option -> ('a1, 'a2, 'a3, 'a4, 'a5)
    installation list -> ('a1, 'a3, 'a5) decision **)

let start same_profile asked these =
  match failed_one these with
  | Some p -> let (which, why) = p in Refuse (One_has_failed (which, why))
  | None ->
    let lenders = filter may_lend these in
    (match lenders with
     | [] -> Refuse No_package
     | source :: _ ->
       (match asked with
        | Some its -> Start_with (source.itself, its)
        | None ->
          let declared = profiles_of same_profile lenders in
          (match declared with
           | [] -> Refuse No_profile_is_known
           | its :: l ->
             (match l with
              | [] -> Start_with (source.itself, its)
              | _ :: _ -> Refuse (Several_profiles declared)))))

(** val another_profile :
    ('a5 -> 'a5 -> bool) -> 'a5 option -> ('a1, 'a2, 'a3, 'a4, 'a5)
    installation -> 'a5 option **)

let another_profile same_profile asked one =
  match asked with
  | Some wanted ->
    (match one.space with
     | Some p ->
       let (_, its) = p in if same_profile its wanted then None else Some its
     | None -> None)
  | None -> (match one.space with
             | Some _ -> None
             | None -> None)

(** val decide :
    ('a4 -> 'a4 -> bool) -> ('a5 -> 'a5 -> bool) -> 'a4 -> 'a5 option ->
    ('a1, 'a2, 'a3, 'a4, 'a5) installation list -> ('a1, 'a3, 'a5) decision **)

let decide same_name same_profile wanted asked all =
  let here = filter is_here all in
  (match find is_left_over here with
   | Some old -> Stop_first (old.itself, false)
   | None ->
     (match find (bears same_name wanted) here with
      | Some one ->
        if one.can_be_read
        then (match another_profile same_profile asked one with
              | Some its -> Refuse (In_another_profile (one.itself, its))
              | None ->
                (match one.stands with
                 | Serving _ ->
                   if one.serves_nobody
                   then if one.opened_by_a_caller
                        then Stop_first (one.itself, true)
                        else Refuse (Operators_serves_nobody one.itself)
                   else Wait_for one.itself
                 | Coming_up -> Wait_for one.itself
                 | Recovering _ -> Wait_for one.itself
                 | Ended why ->
                   if one.opened_by_a_caller
                   then Stop_first (one.itself, false)
                   else Refuse (Operators_has_ended (one.itself, why))
                 | Leaving ->
                   if one.opened_by_a_caller
                   then Wait_until_gone one.itself
                   else Refuse (Operators_is_leaving one.itself)
                 | Removed -> start same_profile asked here))
        else Refuse (Of_another_caller one.itself)
      | None -> start same_profile asked here))

type 'connection listing =
| One_connection of 'connection
| No_connection
| Several_connections
| List_not_read

type so_far =
| Started_it
| Found_it
| Asked_its_worker

type 'connection reply =
| Give of 'connection
| Ask_its_worker of 'connection
| Have_it_replaced
| Nothing_to_give
| Several_to_choose_from

(** val to_answer : so_far -> bool -> 'a1 listing -> 'a1 reply **)

let to_answer before replaced = function
| One_connection one ->
  (match before with
   | Started_it -> Give one
   | Found_it -> Ask_its_worker one
   | Asked_its_worker -> Give one)
| No_connection ->
  (match before with
   | Started_it -> Nothing_to_give
   | Found_it -> if replaced then Nothing_to_give else Have_it_replaced
   | Asked_its_worker ->
     if replaced then Nothing_to_give else Have_it_replaced)
| Several_connections -> Several_to_choose_from
| List_not_read -> Nothing_to_give

type 'worker asked_back =
| Ask of 'worker
| Nobody_reports
| Several_report

(** val to_ask_back : ('a1 -> bool) -> 'a1 list -> 'a1 asked_back **)

let to_ask_back a_callers reporting =
  match filter (fun one -> negb (a_callers one)) reporting with
  | [] -> Nobody_reports
  | only :: l -> (match l with
                  | [] -> Ask only
                  | _ :: _ -> Several_report)
