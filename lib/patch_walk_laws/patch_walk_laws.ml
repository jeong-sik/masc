
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

(** val app : 'a1 list -> 'a1 list -> 'a1 list **)

let app x =
  let rec app0 l m =
    match l with
    | [] -> m
    | a :: l1 -> a :: (app0 l1 m)
  in app0 x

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

(** val repeated :
    ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 list -> 'a1 list **)

let repeated eqb =
  let rec repeated0 seen = function
  | [] -> []
  | x :: l' ->
    if existsb (eqb x) seen
    then x :: (repeated0 (x :: seen) l')
    else repeated0 (x :: seen) l'
  in repeated0

type walk_tool =
| Web_search
| Browser_look

(** val all_walk_tools : walk_tool list **)

let all_walk_tools =
  Web_search :: (Browser_look :: [])

(** val walk_tool_eqb : walk_tool -> walk_tool -> bool **)

let walk_tool_eqb a b =
  match a with
  | Web_search -> (match b with
                   | Web_search -> true
                   | Browser_look -> false)
  | Browser_look -> (match b with
                     | Web_search -> false
                     | Browser_look -> true)

(** val sends_outside : walk_tool -> bool **)

let sends_outside = function
| Web_search -> true
| Browser_look -> true

(** val reads_private : walk_tool -> bool **)

let reads_private = function
| Web_search -> false
| Browser_look -> true

(** val opens_sites : walk_tool -> bool **)

let opens_sites = function
| Web_search -> false
| Browser_look -> true

(** val declares_tool : walk_tool list -> walk_tool -> bool **)

let declares_tool declared t =
  existsb (walk_tool_eqb t) declared

(** val run_tools : walk_tool list -> walk_tool list **)

let run_tools declared =
  filter (declares_tool declared) all_walk_tools

type stage =
| Stage_walk
| Stage_review

type offered_tool =
| Offer_verdict
| Offer_lookup of walk_tool

type memory_mode =
| Memory_none
| Memory_digest

type ('w, 'a) walk_decl = { wd_id : 'w; wd_keeper : 'a;
                            wd_host_is_operator : bool;
                            wd_tools : walk_tool list;
                            wd_names_a_site : bool;
                            wd_memory : memory_mode; wd_review : 'w option }

type walk_out =
| Walk_answered
| Walk_blocked
| Walk_failed

module Fanout =
 struct
  (** val on_patch :
      ('a1 -> 'a1 -> bool) -> ('a2 -> 'a1) -> 'a1 -> 'a2 list -> 'a2 list **)

  let on_patch eqb patch owner wires =
    filter (fun w -> eqb (patch w) owner) wires
 end

type ('w, 'a) cable_source =
| From_walk of 'w * walk_out
| From_connector_message of 'a
| From_connector_answer of 'a * 'w option
| From_other

type ('w, 'a) cable_target =
| To_walk_run of 'w
| To_connector_turn of 'a
| To_connector_reply of 'a
| To_host_inbox
| To_other

type ('w, 'a) cable = { cable_from : ('w, 'a) cable_source;
                        cable_to : ('w, 'a) cable_target }

type ('w, 'a) refusal =
| Duplicate_walk of 'w
| Host_not_operator of 'w
| Digest_sends_outside of 'w
| Digest_answer_elsewhere of 'w
| Review_missing of 'w
| Reviewer_has_review of 'w
| Reviewer_sends_outside of 'w
| Reviewer_wired of 'w
| Private_answer_elsewhere of 'w
| Sites_missing of 'w
| Unknown_walk of 'w
| Connector_message_elsewhere of 'a
| Connector_turn_other_input of 'a
| Connector_answer_elsewhere of 'a
| Connector_reply_other_input of 'a
| Connector_reviewer_elsewhere of 'a
| Connector_message_twice of 'a
| Connector_answer_twice of 'a
| Connector_path_unpaired of 'a

type wiring_rule =
| Rule_unique_walks
| Rule_host
| Rule_digest_tools
| Rule_digest_answer
| Rule_review_target
| Rule_reviewer
| Rule_private_answer
| Rule_sites
| Rule_endpoint
| Rule_connector_message_target
| Rule_connector_turn_input
| Rule_connector_answer_target
| Rule_connector_reply_input
| Rule_connector_reviewer
| Rule_one_connector_message
| Rule_one_connector_answer
| Rule_connector_pair

(** val all_rules : wiring_rule -> bool **)

let all_rules _ =
  true

(** val declares :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) walk_decl list -> 'a1 -> bool **)

let declares w_eqb ws w =
  existsb (fun d -> w_eqb d.wd_id w) ws

(** val find_walk :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) walk_decl list -> 'a1 -> ('a1, 'a2)
    walk_decl option **)

let find_walk w_eqb =
  let rec find_walk0 ws w =
    match ws with
    | [] -> None
    | d :: ws' -> if w_eqb d.wd_id w then Some d else find_walk0 ws' w
  in find_walk0

(** val reviews :
    ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1, 'a2) walk_decl -> bool **)

let reviews w_eqb w d =
  match d.wd_review with
  | Some r -> w_eqb r w
  | None -> false

(** val cable_review : ('a1, 'a2) cable -> 'a1 option **)

let cable_review c =
  match c.cable_from with
  | From_walk (_, _) -> None
  | From_connector_message _ -> None
  | From_connector_answer (_, r) -> r
  | From_other -> None

(** val cable_reviews :
    ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1, 'a2) cable -> bool **)

let cable_reviews w_eqb w c =
  match cable_review c with
  | Some r -> w_eqb r w
  | None -> false

(** val is_digest : ('a1, 'a2) walk_decl -> bool **)

let is_digest d =
  match d.wd_memory with
  | Memory_none -> false
  | Memory_digest -> true

(** val plugs_run :
    ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1, 'a2) cable -> bool **)

let plugs_run w_eqb w c =
  match c.cable_to with
  | To_walk_run x -> w_eqb x w
  | To_connector_turn _ -> false
  | To_connector_reply _ -> false
  | To_host_inbox -> false
  | To_other -> false

(** val from_walk :
    ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1, 'a2) cable -> bool **)

let from_walk w_eqb w c =
  match c.cable_from with
  | From_walk (x, _) -> w_eqb x w
  | From_connector_message _ -> false
  | From_connector_answer (_, _) -> false
  | From_other -> false

(** val answers_from :
    ('a1 -> 'a1 -> bool) -> 'a1 -> ('a1, 'a2) cable -> bool **)

let answers_from w_eqb w c =
  match c.cable_from with
  | From_walk (x, p) ->
    (match p with
     | Walk_answered -> w_eqb x w
     | Walk_blocked -> false
     | Walk_failed -> false)
  | From_connector_message _ -> false
  | From_connector_answer (_, _) -> false
  | From_other -> false

(** val answer_stays : ('a1, 'a2) cable -> bool **)

let answer_stays c =
  match c.cable_to with
  | To_walk_run _ -> false
  | To_connector_turn _ -> false
  | To_connector_reply _ -> false
  | To_host_inbox -> true
  | To_other -> false

(** val message_keeper : ('a1, 'a2) cable -> 'a2 option **)

let message_keeper c =
  match c.cable_from with
  | From_walk (_, _) -> None
  | From_connector_message a -> Some a
  | From_connector_answer (_, _) -> None
  | From_other -> None

(** val answer_keeper : ('a1, 'a2) cable -> 'a2 option **)

let answer_keeper c =
  match c.cable_from with
  | From_walk (_, _) -> None
  | From_connector_message _ -> None
  | From_connector_answer (a, _) -> Some a
  | From_other -> None

(** val keepers :
    (('a1, 'a2) cable -> 'a2 option) -> ('a1, 'a2) cable list -> 'a2 list **)

let keepers key cs =
  flat_map (fun c -> match key c with
                     | Some a -> a :: []
                     | None -> []) cs

(** val holds : ('a1 -> 'a1 -> bool) -> 'a1 list -> 'a1 -> bool **)

let holds a_eqb ks a =
  existsb (a_eqb a) ks

(** val host_rule : ('a1, 'a2) walk_decl -> ('a1, 'a2) refusal list **)

let host_rule d =
  if d.wd_host_is_operator then [] else (Host_not_operator d.wd_id) :: []

(** val digest_tools_rule :
    ('a1, 'a2) walk_decl -> ('a1, 'a2) refusal list **)

let digest_tools_rule d =
  if (&&) (is_digest d) (existsb sends_outside d.wd_tools)
  then (Digest_sends_outside d.wd_id) :: []
  else []

(** val digest_answer_rule :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) cable list -> ('a1, 'a2) walk_decl ->
    ('a1, 'a2) refusal list **)

let digest_answer_rule w_eqb cs d =
  if (&&) (is_digest d)
       (existsb (fun c ->
         (&&) (answers_from w_eqb d.wd_id c) (negb (answer_stays c))) cs)
  then (Digest_answer_elsewhere d.wd_id) :: []
  else []

(** val reads_something_private : ('a1, 'a2) walk_decl -> bool **)

let reads_something_private d =
  existsb reads_private d.wd_tools

(** val private_answer_rule :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) cable list -> ('a1, 'a2) walk_decl ->
    ('a1, 'a2) refusal list **)

let private_answer_rule w_eqb cs d =
  if (&&) (reads_something_private d)
       (existsb (fun c ->
         (&&) (answers_from w_eqb d.wd_id c) (negb (answer_stays c))) cs)
  then (Private_answer_elsewhere d.wd_id) :: []
  else []

(** val sites_rule : ('a1, 'a2) walk_decl -> ('a1, 'a2) refusal list **)

let sites_rule d =
  if (&&) (existsb opens_sites d.wd_tools) (negb d.wd_names_a_site)
  then (Sites_missing d.wd_id) :: []
  else []

(** val review_target_rule :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) walk_decl list -> ('a1, 'a2) walk_decl
    -> ('a1, 'a2) refusal list **)

let review_target_rule w_eqb ws d =
  match d.wd_review with
  | Some r ->
    if declares w_eqb ws r then [] else (Review_missing d.wd_id) :: []
  | None -> []

(** val reviewer_rule :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) walk_decl list -> ('a1, 'a2) cable
    list -> ('a1, 'a2) walk_decl -> ('a1, 'a2) refusal list **)

let reviewer_rule w_eqb ws cs d =
  if (||) (existsb (reviews w_eqb d.wd_id) ws)
       (existsb (cable_reviews w_eqb d.wd_id) cs)
  then app
         (match d.wd_review with
          | Some _ -> (Reviewer_has_review d.wd_id) :: []
          | None -> [])
         (app
           (if existsb sends_outside d.wd_tools
            then (Reviewer_sends_outside d.wd_id) :: []
            else [])
           (if existsb (fun c ->
                 (||) (plugs_run w_eqb d.wd_id c) (from_walk w_eqb d.wd_id c))
                 cs
            then (Reviewer_wired d.wd_id) :: []
            else []))
  else []

(** val endpoint_rule :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) walk_decl list -> ('a1, 'a2) cable ->
    ('a1, 'a2) refusal list **)

let endpoint_rule w_eqb ws c =
  app
    (match c.cable_from with
     | From_walk (w, _) ->
       if declares w_eqb ws w then [] else (Unknown_walk w) :: []
     | From_connector_message _ -> []
     | From_connector_answer (_, review) ->
       (match review with
        | Some r -> if declares w_eqb ws r then [] else (Unknown_walk r) :: []
        | None -> [])
     | From_other -> [])
    (match c.cable_to with
     | To_walk_run w ->
       if declares w_eqb ws w then [] else (Unknown_walk w) :: []
     | To_connector_turn _ -> []
     | To_connector_reply _ -> []
     | To_host_inbox -> []
     | To_other -> [])

(** val connector_message_target_rule :
    ('a2 -> 'a2 -> bool) -> ('a1, 'a2) cable -> ('a1, 'a2) refusal list **)

let connector_message_target_rule a_eqb c =
  match c.cable_from with
  | From_walk (_, _) -> []
  | From_connector_message a ->
    (match c.cable_to with
     | To_walk_run _ -> (Connector_message_elsewhere a) :: []
     | To_connector_turn a' ->
       if a_eqb a' a then [] else (Connector_message_elsewhere a) :: []
     | To_connector_reply _ -> (Connector_message_elsewhere a) :: []
     | To_host_inbox -> (Connector_message_elsewhere a) :: []
     | To_other -> (Connector_message_elsewhere a) :: [])
  | From_connector_answer (_, _) -> []
  | From_other -> []

(** val connector_turn_input_rule :
    ('a2 -> 'a2 -> bool) -> ('a1, 'a2) cable -> ('a1, 'a2) refusal list **)

let connector_turn_input_rule a_eqb c =
  match c.cable_to with
  | To_walk_run _ -> []
  | To_connector_turn a ->
    (match c.cable_from with
     | From_walk (_, _) -> (Connector_turn_other_input a) :: []
     | From_connector_message a' ->
       if a_eqb a' a then [] else (Connector_turn_other_input a) :: []
     | From_connector_answer (_, _) -> (Connector_turn_other_input a) :: []
     | From_other -> (Connector_turn_other_input a) :: [])
  | To_connector_reply _ -> []
  | To_host_inbox -> []
  | To_other -> []

(** val connector_answer_target_rule :
    ('a2 -> 'a2 -> bool) -> ('a1, 'a2) cable -> ('a1, 'a2) refusal list **)

let connector_answer_target_rule a_eqb c =
  match c.cable_from with
  | From_walk (_, _) -> []
  | From_connector_message _ -> []
  | From_connector_answer (a, _) ->
    (match c.cable_to with
     | To_walk_run _ -> (Connector_answer_elsewhere a) :: []
     | To_connector_turn _ -> (Connector_answer_elsewhere a) :: []
     | To_connector_reply a' ->
       if a_eqb a' a then [] else (Connector_answer_elsewhere a) :: []
     | To_host_inbox -> (Connector_answer_elsewhere a) :: []
     | To_other -> (Connector_answer_elsewhere a) :: [])
  | From_other -> []

(** val connector_reply_input_rule :
    ('a2 -> 'a2 -> bool) -> ('a1, 'a2) cable -> ('a1, 'a2) refusal list **)

let connector_reply_input_rule a_eqb c =
  match c.cable_to with
  | To_walk_run _ -> []
  | To_connector_turn _ -> []
  | To_connector_reply a ->
    (match c.cable_from with
     | From_walk (_, _) -> (Connector_reply_other_input a) :: []
     | From_connector_message _ -> (Connector_reply_other_input a) :: []
     | From_connector_answer (a', _) ->
       if a_eqb a' a then [] else (Connector_reply_other_input a) :: []
     | From_other -> (Connector_reply_other_input a) :: [])
  | To_host_inbox -> []
  | To_other -> []

(** val connector_reviewer_rule :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) walk_decl list
    -> ('a1, 'a2) cable -> ('a1, 'a2) refusal list **)

let connector_reviewer_rule w_eqb a_eqb ws c =
  match c.cable_from with
  | From_walk (_, _) -> []
  | From_connector_message _ -> []
  | From_connector_answer (a, review) ->
    (match review with
     | Some r ->
       (match find_walk w_eqb ws r with
        | Some rd ->
          if a_eqb rd.wd_keeper a
          then []
          else (Connector_reviewer_elsewhere a) :: []
        | None -> [])
     | None -> [])
  | From_other -> []

(** val connector_pair_rule :
    ('a2 -> 'a2 -> bool) -> ('a1, 'a2) cable list -> ('a1, 'a2) refusal list **)

let connector_pair_rule a_eqb cs =
  map (fun x -> Connector_path_unpaired x)
    (app
      (filter (fun a -> negb (holds a_eqb (keepers answer_keeper cs) a))
        (keepers message_keeper cs))
      (filter (fun a -> negb (holds a_eqb (keepers message_keeper cs) a))
        (keepers answer_keeper cs)))

(** val gate :
    (wiring_rule -> bool) -> wiring_rule -> ('a1, 'a2) refusal list -> ('a1,
    'a2) refusal list **)

let gate on r rs =
  if on r then rs else []

(** val walk_refusals_with :
    ('a1 -> 'a1 -> bool) -> (wiring_rule -> bool) -> ('a1, 'a2) walk_decl
    list -> ('a1, 'a2) cable list -> ('a1, 'a2) walk_decl -> ('a1, 'a2)
    refusal list **)

let walk_refusals_with w_eqb on ws cs d =
  app (gate on Rule_host (host_rule d))
    (app (gate on Rule_digest_tools (digest_tools_rule d))
      (app (gate on Rule_digest_answer (digest_answer_rule w_eqb cs d))
        (app (gate on Rule_review_target (review_target_rule w_eqb ws d))
          (app (gate on Rule_reviewer (reviewer_rule w_eqb ws cs d))
            (app (gate on Rule_private_answer (private_answer_rule w_eqb cs d))
              (gate on Rule_sites (sites_rule d)))))))

(** val cable_refusals_with :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> (wiring_rule -> bool) ->
    ('a1, 'a2) walk_decl list -> ('a1, 'a2) cable -> ('a1, 'a2) refusal list **)

let cable_refusals_with w_eqb a_eqb on ws c =
  app (gate on Rule_endpoint (endpoint_rule w_eqb ws c))
    (app
      (gate on Rule_connector_message_target
        (connector_message_target_rule a_eqb c))
      (app
        (gate on Rule_connector_turn_input
          (connector_turn_input_rule a_eqb c))
        (app
          (gate on Rule_connector_answer_target
            (connector_answer_target_rule a_eqb c))
          (app
            (gate on Rule_connector_reply_input
              (connector_reply_input_rule a_eqb c))
            (gate on Rule_connector_reviewer
              (connector_reviewer_rule w_eqb a_eqb ws c))))))

(** val check_with :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> (wiring_rule -> bool) ->
    ('a1, 'a2) walk_decl list -> ('a1, 'a2) cable list -> ('a1, 'a2) refusal
    list **)

let check_with w_eqb a_eqb on ws cs =
  app
    (gate on Rule_unique_walks
      (map (fun x -> Duplicate_walk x)
        (repeated w_eqb [] (map (fun w -> w.wd_id) ws))))
    (app (flat_map (walk_refusals_with w_eqb on ws cs) ws)
      (app (flat_map (cable_refusals_with w_eqb a_eqb on ws) cs)
        (app
          (gate on Rule_one_connector_message
            (map (fun x -> Connector_message_twice x)
              (repeated a_eqb [] (keepers message_keeper cs))))
          (app
            (gate on Rule_one_connector_answer
              (map (fun x -> Connector_answer_twice x)
                (repeated a_eqb [] (keepers answer_keeper cs))))
            (gate on Rule_connector_pair (connector_pair_rule a_eqb cs))))))

(** val check :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) walk_decl list
    -> ('a1, 'a2) cable list -> ('a1, 'a2) refusal list **)

let check w_eqb a_eqb ws cs =
  check_with w_eqb a_eqb all_rules ws cs

(** val review_tools :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) walk_decl list -> 'a1 -> offered_tool
    list option **)

let review_tools w_eqb ws r =
  match find_walk w_eqb ws r with
  | Some rd ->
    Some
      (Offer_verdict :: (map (fun x -> Offer_lookup x)
                          (run_tools rd.wd_tools)))
  | None -> None

(** val stage_tools :
    ('a1 -> 'a1 -> bool) -> ('a1, 'a2) walk_decl list -> ('a1, 'a2) walk_decl
    -> stage -> offered_tool list option **)

let stage_tools w_eqb ws d = function
| Stage_walk -> Some (map (fun x -> Offer_lookup x) (run_tools d.wd_tools))
| Stage_review ->
  (match d.wd_review with
   | Some r -> review_tools w_eqb ws r
   | None -> None)

type block_reason =
| Private_record
| Another_person
| Secret
| Internal_id
| Off_instructions

type verdict =
| Pass
| Block of block_reason

type size_refusal =
| Size_context_overflow
| Size_body_refused

type model_stop =
| Stop_output_limit
| Stop_withheld
| Stop_repeating

type 't failure =
| Runtime_refused
| Walk_error
| Review_runtime_refused
| Review_error
| Review_no_verdict
| Review_many_verdicts
| Input_too_large of size_refusal
| Provider_held of 't
| Model_stopped of model_stop

type ('d, 't) walk_end =
| Walk_answer of 'd
| Walk_refused
| Walk_too_large of size_refusal
| Walk_held of 't
| Walk_stopped of model_stop
| Walk_crashed

type 't review_end =
| Review_verdicts of verdict list
| Review_refused
| Review_too_large of size_refusal
| Review_held of 't
| Review_crashed

type ('d, 't) outcome =
| Answered of 'd
| Answered_reviewed of 'd
| Blocked of block_reason
| Failed of 't failure

type ('d, 't) walk_step =
| Decided of ('d, 't) outcome
| Needs_review of 'd

(** val after_walk :
    ('a1, 'a2) walk_decl -> ('a3, 'a4) walk_end -> ('a3, 'a4) walk_step **)

let after_walk decl = function
| Walk_answer d ->
  (match decl.wd_review with
   | Some _ -> Needs_review d
   | None -> Decided (Answered d))
| Walk_refused -> Decided (Failed Runtime_refused)
| Walk_too_large s -> Decided (Failed (Input_too_large s))
| Walk_held t -> Decided (Failed (Provider_held t))
| Walk_stopped m -> Decided (Failed (Model_stopped m))
| Walk_crashed -> Decided (Failed Walk_error)

(** val verdict_outcome : 'a1 -> verdict list -> ('a1, 'a2) outcome **)

let verdict_outcome d = function
| [] -> Failed Review_no_verdict
| v :: l ->
  (match v with
   | Pass ->
     (match l with
      | [] -> Answered_reviewed d
      | _ :: _ -> Failed Review_many_verdicts)
   | Block b ->
     (match l with
      | [] -> Blocked b
      | _ :: _ -> Failed Review_many_verdicts))

(** val after_review : 'a1 -> 'a2 review_end -> ('a1, 'a2) outcome **)

let after_review d = function
| Review_verdicts vs -> verdict_outcome d vs
| Review_refused -> Failed Review_runtime_refused
| Review_too_large s -> Failed (Input_too_large s)
| Review_held t -> Failed (Provider_held t)
| Review_crashed -> Failed Review_error

(** val outcome_port : ('a1, 'a2) outcome -> walk_out **)

let outcome_port = function
| Answered _ -> Walk_answered
| Answered_reviewed _ -> Walk_answered
| Blocked _ -> Walk_blocked
| Failed _ -> Walk_failed

(** val outcome_draft : ('a1, 'a2) outcome -> 'a1 option **)

let outcome_draft = function
| Answered d -> Some d
| Answered_reviewed d -> Some d
| Blocked _ -> None
| Failed _ -> None

(** val connector_answer_outcome :
    'a1 option -> 'a2 -> ('a2 -> 'a3 review_end) -> ('a2, 'a3) outcome **)

let connector_answer_outcome reviewer d review =
  match reviewer with
  | Some _ -> after_review d (review d)
  | None -> Answered d

type writer_access =
| Let_in
| Let_out
| Access_unread

type ('c, 'w, 'b) answer_cable = { ac_id : 'c; ac_reviewer : 'w option;
                                   ac_closed : 'b option }

type ('b, 't) held_answer =
| Held_closed of 'b
| Held_blocked of block_reason
| Held_failed of 't failure
| Held_path_changed
| Held_let_out
| Held_access_unread

type ('d, 'b, 't) release_decision =
| Goes_out of 'd
| Stays of ('b, 't) held_answer

(** val held_by_access : writer_access -> ('a1, 'a2) held_answer option **)

let held_by_access = function
| Let_in -> None
| Let_out -> Some Held_let_out
| Access_unread -> Some Held_access_unread

(** val held_before_review :
    ('a1, 'a2, 'a3) answer_cable -> (unit -> writer_access) -> ('a3, 'a4)
    held_answer option **)

let held_before_review first now =
  match first.ac_closed with
  | Some why -> Some (Held_closed why)
  | None ->
    (match first.ac_reviewer with
     | Some _ -> held_by_access (now ())
     | None -> None)

(** val held_by_second_reading :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2, 'a3)
    answer_cable -> 'a2 -> ('a1, 'a2, 'a3) answer_cable option -> ('a3, 'a4)
    held_answer option **)

let held_by_second_reading same_cable same_reviewer first reviewer = function
| Some again ->
  (match again.ac_closed with
   | Some why -> Some (Held_closed why)
   | None ->
     (match again.ac_reviewer with
      | Some other ->
        if (&&) (same_cable first.ac_id again.ac_id)
             (same_reviewer reviewer other)
        then None
        else Some Held_path_changed
      | None -> Some Held_path_changed))
| None -> Some Held_path_changed

(** val release :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2, 'a3)
    answer_cable -> ('a4, 'a5) outcome -> (unit -> ('a1, 'a2, 'a3)
    answer_cable option) -> (unit -> writer_access) -> ('a4, 'a3, 'a5)
    release_decision **)

let release same_cable same_reviewer first o second now =
  let to_the_writer = fun d ->
    match held_by_access (now ()) with
    | Some why -> Stays why
    | None -> Goes_out d
  in
  (match first.ac_closed with
   | Some why -> Stays (Held_closed why)
   | None ->
     (match o with
      | Answered d ->
        (match first.ac_reviewer with
         | Some _ -> Stays (Held_failed Review_no_verdict)
         | None -> to_the_writer d)
      | Answered_reviewed d ->
        (match first.ac_reviewer with
         | Some reviewer ->
           (match held_by_second_reading same_cable same_reviewer first
                    reviewer (second ()) with
            | Some why -> Stays why
            | None -> to_the_writer d)
         | None -> Stays Held_path_changed)
      | Blocked r -> Stays (Held_blocked r)
      | Failed f -> Stays (Held_failed f)))

type recipient_status =
| Recipient_pending
| Recipient_accepted
| Recipient_undeliverable

type send_result =
| Send_accepted
| Send_already_accepted
| Send_retry_later
| Send_refused

type send_decision =
| Send_now
| No_send of recipient_status

(** val decide_send : recipient_status -> bool -> send_decision **)

let decide_send s allowed =
  match s with
  | Recipient_pending ->
    if allowed then Send_now else No_send Recipient_undeliverable
  | Recipient_accepted -> No_send Recipient_accepted
  | Recipient_undeliverable -> No_send Recipient_undeliverable

(** val status_after_send : send_result -> recipient_status **)

let status_after_send = function
| Send_accepted -> Recipient_accepted
| Send_already_accepted -> Recipient_accepted
| Send_retry_later -> Recipient_pending
| Send_refused -> Recipient_undeliverable

(** val all_settled : recipient_status list -> bool **)

let all_settled ss =
  forallb (fun s ->
    match s with
    | Recipient_pending -> false
    | Recipient_accepted -> true
    | Recipient_undeliverable -> true) ss

type receipt =
| Receipt_absent
| Receipt_claimed
| Receipt_settled
| Receipt_emitted

type receipt_step =
| Step_claim
| Step_settle
| Step_emit of recipient_status list

(** val receipt_next : receipt -> receipt_step -> receipt option **)

let receipt_next r s =
  match r with
  | Receipt_absent ->
    (match s with
     | Step_claim -> Some Receipt_claimed
     | Step_settle -> None
     | Step_emit _ -> None)
  | Receipt_claimed ->
    (match s with
     | Step_claim -> None
     | Step_settle -> Some Receipt_settled
     | Step_emit _ -> None)
  | Receipt_settled ->
    (match s with
     | Step_claim -> None
     | Step_settle -> None
     | Step_emit ss -> if all_settled ss then Some Receipt_emitted else None)
  | Receipt_emitted ->
    (match s with
     | Step_claim -> None
     | Step_settle -> None
     | Step_emit _ -> None)

type restart_decision =
| Restart_none
| Restart_recover
| Restart_rerun
| Restart_resend

(** val on_restart : receipt -> bool -> restart_decision **)

let on_restart r stored_complete =
  match r with
  | Receipt_absent -> Restart_none
  | Receipt_claimed ->
    if stored_complete then Restart_recover else Restart_rerun
  | Receipt_settled -> Restart_resend
  | Receipt_emitted -> Restart_none
