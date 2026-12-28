
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true



(** val map : ('a1 -> 'a2) -> 'a1 list -> 'a2 list **)

let map f =
  let rec map0 = function
  | [] -> []
  | a :: l0 -> (f a) :: (map0 l0)
  in map0

type decision =
| Deliver
| Wait
| Retire

(** val route : bool -> bool -> decision **)

let route intended installed =
  if intended then if installed then Deliver else Wait else Retire

(** val prepare : bool -> bool -> bool -> bool -> bool -> bool -> decision **)

let prepare successor own connected speaking committed queued =
  route ((&&) successor own)
    ((&&) ((&&) ((&&) connected (negb speaking)) (negb committed))
      (negb queued))

(** val returning : bool -> bool -> bool -> decision **)

let returning same_role same_person connected =
  route ((&&) same_role same_person) connected

(** val guest :
    bool -> bool -> bool -> bool -> bool -> bool -> bool -> bool -> decision **)

let guest shared started early back panel named usable ready =
  if shared
  then route ((&&) ((&&) started (negb early)) (negb back)) ready
  else if (||) (negb panel) (negb named)
       then Retire
       else if started
            then route true ready
            else if early then route true usable else Retire

(** val together : decision -> decision -> decision **)

let together assignment link =
  match assignment with
  | Deliver -> link
  | Wait -> (match link with
             | Deliver -> Wait
             | Wait -> Wait
             | Retire -> Retire)
  | Retire -> Retire

(** val presenter : bool -> bool -> bool -> bool -> bool -> bool **)

let presenter same scheduled shift fresh programme =
  (&&) same (if scheduled then (&&) shift fresh else programme)

(** val booking : bool -> bool -> bool -> bool -> bool -> decision **)

let booking invited future assigned allowed original =
  route ((&&) ((&&) ((&&) ((&&) invited future) assigned) allowed) original)
    true

(** val cover : bool -> bool -> bool -> bool -> bool -> bool -> decision **)

let cover awaited same eligible busy closing room =
  route
    ((&&)
      ((&&) ((&&) ((&&) ((&&) awaited same) eligible) (negb busy))
        (negb closing))
      room)
    true

(** val reply : bool -> bool -> bool -> bool -> bool -> decision **)

let reply early declined decision_recorded current answer =
  if (&&) early declined
  then route decision_recorded true
  else route ((&&) current ((||) declined answer)) true

type interval =
| Silence
| Covering
| Between_cuts
| Other_audio

type backlog =
| Empty
| Bulletins
| Committed

(** val heard_during :
    interval -> bool -> bool -> bool -> bool -> decision **)

let heard_during air quiet preferred reminder retried =
  match air with
  | Silence -> route true ((&&) quiet preferred)
  | Covering -> route true preferred
  | Between_cuts -> if (||) reminder retried then Wait else Retire
  | Other_audio -> Wait

(** val in_break :
    bool -> bool -> backlog -> decision -> decision -> decision **)

let in_break valid occupied queue air report =
  if (&&) valid (negb occupied)
  then (match queue with
        | Empty -> together air report
        | Bulletins -> Wait
        | Committed -> Retire)
  else Retire

(** val first_copy : bool -> bool -> bool **)

let first_copy writer already_told =
  negb ((||) writer already_told)

type reader =
| At_mic
| At_desk
| Unnamed

(** val story_for : reader -> bool -> bool -> bool -> bool -> decision **)

let story_for who open_now mic desk shared =
  let right =
    match who with
    | At_mic -> mic
    | At_desk -> desk
    | Unnamed -> (&&) (negb shared) ((||) mic desk)
  in
  route ((&&) open_now right) true

(** val audience : 'a1 option -> 'a1 list -> ('a1 * bool) list **)

let audience host desks =
  let rest = map (fun who -> (who, false)) desks in
  (match host with
   | Some who -> (who, true) :: rest
   | None -> rest)

type mailing =
| No_letter
| First_edition
| After_receipt

(** val announce : bool -> bool -> bool option -> mailing **)

let announce live assigned unchanged =
  if (&&) live assigned
  then (match unchanged with
        | Some same -> if same then No_letter else After_receipt
        | None -> First_edition)
  else No_letter

(** val calendar : bool -> bool -> bool -> bool option -> decision **)

let calendar fresh intended enabled known =
  if fresh
  then if (&&) intended enabled
       then (match known with
             | Some same -> route same true
             | None -> Wait)
       else Retire
  else Wait

type invitation =
| No_call
| Preview
| Direct
| Shared

(** val invite : bool -> bool -> bool -> bool -> bool -> invitation **)

let invite current aired early direct cue =
  if current
  then if aired
       then if (&&) (negb direct) cue then Shared else Direct
       else if (&&) early direct then Preview else No_call
  else No_call
