
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



type ('name, 'heading, 'words) line = { key : 'name; sort : 'heading;
                                        needs : 'name list; text : 'words }

(** val keys : ('a1, 'a2, 'a3) line list -> 'a1 list **)

let keys lines =
  Stdlib.List.map (fun l -> l.key) lines

(** val among : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> bool **)

let among same one names =
  Stdlib.List.exists (same one) names

(** val line_of :
    ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1, 'a2, 'a3) line list -> ('a1, 'a2,
    'a3) line option **)

let line_of same one lines =
  Stdlib.List.find_opt (fun it -> same it.key one) lines

type 'name ordering =
| Ordered of 'name list
| Twice of 'name
| Missing of 'name * 'name
| Circle of 'name list

(** val twice :
    ('a1 -> 'a1 -> bool) -> 'a1 list -> ('a1, 'a2, 'a3) line list -> 'a1
    option **)

let twice same =
  let rec twice0 above = function
  | [] -> None
  | it :: below ->
    if among same it.key above
    then Some it.key
    else twice0 (it.key :: above) below
  in twice0

(** val missing :
    ('a1 -> 'a1 -> bool) -> 'a1 list -> ('a1, 'a2, 'a3) line list ->
    ('a1 * 'a1) option **)

let missing same =
  let rec missing0 known = function
  | [] -> None
  | it :: below ->
    (match Stdlib.List.find_opt (fun what -> negb (among same what known))
             it.needs with
     | Some what -> Some (it.key, what)
     | None -> missing0 known below)
  in missing0

type 'name walk =
| Placed of 'name list
| Round of 'name list

(** val each :
    ('a1 -> 'a1 list -> 'a1 walk) -> 'a1 list -> 'a1 list -> 'a1 walk **)

let each put0 =
  let rec each0 put1 wanted placed =
    match wanted with
    | [] -> Placed placed
    | one :: more ->
      (match put1 one placed with
       | Placed after -> each0 put1 more after
       | Round names -> Round names)
  in each0 put0

(** val back_to : ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 list -> 'a1 list **)

let back_to same =
  let rec back_to0 one = function
  | [] -> []
  | last :: before ->
    if same last one then last :: [] else last :: (back_to0 one before)
  in back_to0

(** val place :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2, 'a3) line list -> int -> 'a1 list ->
    'a1 -> 'a1 list -> 'a1 walk **)

let place same =
  let rec place0 lines deep open0 one placed =
    if among same one placed
    then Placed placed
    else if among same one open0
         then Round (Stdlib.List.rev (back_to same one open0))
         else ((fun z s n -> if n <= 0 then z () else s (n - 1))
                 (fun _ -> Round [])
                 (fun deep0 ->
                 match line_of same one lines with
                 | Some it ->
                   (match each (place0 lines deep0 (one :: open0)) it.needs
                            placed with
                    | Placed after -> Placed (one :: after)
                    | Round names -> Round names)
                 | None -> Placed (one :: placed))
                 deep)
  in place0

(** val order :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2, 'a3) line list -> 'a1 ordering **)

let order same lines =
  match twice same [] lines with
  | Some one -> Twice one
  | None ->
    (match missing same (keys lines) lines with
     | Some p -> let (who, what) = p in Missing (who, what)
     | None ->
       (match each (place same lines (Stdlib.List.length lines) [])
                (keys lines) [] with
        | Placed names -> Ordered (Stdlib.List.rev names)
        | Round names -> Circle names))

type ('name, 'heading, 'words) change =
| Put of ('name, 'heading, 'words) line
| Drop of 'name

type ('name, 'heading, 'words) amended =
| Amended of ('name, 'heading, 'words) line list
| Not_there of 'name

(** val without :
    ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1, 'a2, 'a3) line list -> ('a1, 'a2,
    'a3) line list **)

let without same one lines =
  Stdlib.List.filter (fun it -> negb (same it.key one)) lines

(** val put :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2, 'a3) line -> ('a1, 'a2, 'a3) line list
    -> ('a1, 'a2, 'a3) line list **)

let put same =
  let rec put0 new0 = function
  | [] -> new0 :: []
  | it :: below ->
    if same it.key new0.key
    then new0 :: (without same new0.key below)
    else it :: (put0 new0 below)
  in put0

(** val amend :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2, 'a3) change list -> ('a1, 'a2, 'a3)
    line list -> ('a1, 'a2, 'a3) amended **)

let amend same =
  let rec amend0 changes lines =
    match changes with
    | [] -> Amended lines
    | c :: later ->
      (match c with
       | Put new0 -> amend0 later (put same new0 lines)
       | Drop one ->
         if among same one (keys lines)
         then amend0 later (without same one lines)
         else Not_there one)
  in amend0

(** val along :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2, 'a3) line list -> int -> 'a1 list ->
    'a1 list -> 'a1 list **)

let along same =
  let rec along0 from steps wanted here =
    (fun z s n -> if n <= 0 then z () else s (n - 1))
      (fun _ -> here)
      (fun steps0 ->
      match wanted with
      | [] -> here
      | one :: more ->
        if among same one here
        then along0 from steps0 more here
        else (match line_of same one from with
              | Some it ->
                along0 from steps0 (Stdlib.List.append it.needs more)
                  (one :: here)
              | None -> along0 from steps0 more here))
      steps
  in along0

(** val under :
    ('a2 -> bool) -> ('a1, 'a2, 'a3) line list -> ('a1, 'a2, 'a3) line list **)

let under taken lines =
  Stdlib.List.filter (fun it -> taken it.sort) lines

(** val arrived :
    ('a1 -> 'a1 -> bool) -> ('a2 -> bool) -> ('a1, 'a2, 'a3) line list ->
    ('a1, 'a2, 'a3) line list -> 'a1 list **)

let arrived same taken onto from =
  let wanted = Stdlib.List.concat_map (fun l -> l.needs) (under taken from) in
  along same from
    ((+) (Stdlib.List.length wanted)
      (Stdlib.List.length (Stdlib.List.concat_map (fun l -> l.needs) from)))
    wanted (Stdlib.List.append (keys (under taken from)) (keys onto))

(** val in_place_of :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2, 'a3) line list -> ('a1, 'a2, 'a3) line
    -> ('a1, 'a2, 'a3) line **)

let in_place_of same lines old =
  match line_of same old.key lines with
  | Some it -> it
  | None -> old

(** val pushed :
    ('a1 -> 'a1 -> bool) -> int -> 'a1 list -> ('a1, 'a2, 'a3) line list ->
    'a1 list **)

let pushed same =
  let rec pushed0 steps names lines =
    (fun z s n -> if n <= 0 then z () else s (n - 1))
      (fun _ -> names)
      (fun steps0 ->
      match names with
      | [] -> []
      | one :: more ->
        let (moved, others) =
          Stdlib.List.partition (fun it -> among same one it.needs) lines
        in
        one :: (pushed0 steps0 (Stdlib.List.append (keys moved) more) others))
      steps
  in pushed0

(** val hangs_on :
    ('a1 -> 'a1 -> bool) -> 'a1 list -> ('a1, 'a2, 'a3) line -> bool **)

let hangs_on same names it =
  Stdlib.List.exists (fun one -> among same one names) it.needs

(** val unmoved :
    ('a1 -> 'a1 -> bool) -> 'a1 list -> ('a1, 'a2, 'a3) line list -> ('a1,
    'a2, 'a3) line list **)

let unmoved same names lines =
  let reached =
    pushed same ((+) (Stdlib.List.length names) (Stdlib.List.length lines))
      names lines
  in
  Stdlib.List.filter (fun it -> negb (hangs_on same reached it)) lines

(** val take :
    ('a1 -> 'a1 -> bool) -> ('a2 -> bool) -> ('a1, 'a2, 'a3) line list ->
    ('a1, 'a2, 'a3) line list -> ('a1, 'a2, 'a3) line list * 'a1 list **)

let take same taken onto from =
  let there = arrived same taken onto from in
  let came = under taken from in
  let own =
    Stdlib.List.filter (fun it -> negb (among same it.key (keys came))) onto
  in
  ((Stdlib.List.append (Stdlib.List.map (in_place_of same came) onto)
     (Stdlib.List.filter (fun it ->
       (&&) (among same it.key there) (negb (among same it.key (keys onto))))
       from)),
  (keys (under taken (unmoved same (keys came) own))))

type ('name, 'heading, 'words) telling = { asked : ('name, 'heading, 'words)
                                                   line list;
                                           followed : ('name, 'heading,
                                                      'words) line list;
                                           unasked : ('name, 'heading,
                                                     'words) line list }

(** val told :
    ('a1 -> 'a1 -> bool) -> 'a1 list -> ('a1, 'a2, 'a3) line list -> ('a1,
    'a2, 'a3) telling **)

let told same edited changed =
  let others =
    Stdlib.List.filter (fun it -> negb (among same it.key edited)) changed
  in
  let reached =
    pushed same ((+) (Stdlib.List.length edited) (Stdlib.List.length others))
      edited others
  in
  { asked =
  (Stdlib.List.filter (fun it -> among same it.key edited) changed);
  followed = (Stdlib.List.filter (hangs_on same reached) others); unasked =
  (Stdlib.List.filter (fun it -> negb (hangs_on same reached it)) others) }
