
(** val negb : bool -> bool **)

let negb = function
| true -> false
| false -> true

(** val fst : ('a1 * 'a2) -> 'a1 **)

let fst = function
| (x, _) -> x

(** val snd : ('a1 * 'a2) -> 'a2 **)

let snd = function
| (_, y) -> y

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

type ('p, 's) identity =
| Slack_account of 's option * 's
| Discord_account of 's
| Masc_person of 'p
| Operator_console
| Bot_app of 's
| Web_domain of 's
| Addon_output of 's * 's
| Workspace
| Unknown_writer

type poster =
| This_bot
| App
| Account

type 'p principal =
| Person of 'p
| Operator
| Nobody

type standing =
| Linked_person
| Guest
| Stranger
| Bot
| Web
| Addon_outside
| Workspace_file
| Unknown

type effect_kind =
| Within
| Answers_here
| Posts_elsewhere
| Hands_off
| Persists
| Writes_outside
| Sends_to_network
| Runs_code

type 'p account_fact =
| Linked of 'p * bool
| Admitted_guest
| No_grant
| Not_read

type 'k rule = { rule_keeper : 'k; rule_writers : standing list;
                 rule_ask : effect_kind list }

type 'k rules_state =
| Rules_read of 'k rule list
| Rules_unread

type ('p, 's) record_state =
| Recorded of ('p, 's) identity list
| Unrecorded

type verdict =
| Run
| Ask

type answerer =
| No_question
| Asks_judge
| Asks_person

(** val queue_chat_review : answerer -> bool -> bool **)

let queue_chat_review who bounded =
  match who with
  | No_question -> false
  | Asks_judge -> false
  | Asks_person -> negb bounded

type ('p, 's) tool_ref =
| Known of effect_kind * ('p, 's) identity list
| Unresolved

type ('p, 's) entry =
| Installed
| Spoken of ('p, 's) identity
| Embedded of ('p, 's) identity list
| Host_signal of ('p, 's) identity list
| Carried_row of ('p, 's) identity list option
| Tool_result of ('p, 's) tool_ref
| Native_runtime_start

type 'p speaker =
| Dashboard of 'p option * bool
| Linked_channel_person of 'p
| Unverified_channel_person
| Agent_session
| Keeper_sender of 'p principal
| Autonomous_wake of 'p option
| Schedule_tick of 'p principal
| Resumed of 'p principal

type 'p input_speaker =
| Owner_spoke of 'p option * bool
| Account_spoke of 'p option
| Guest_spoke
| Keeper_spoke
| Session_spoke
| Host_woke
| Host_resumed

type 'p managers = { person_manages : ('p -> bool); console_manages : bool }

type ('p, 's) grant = { granted_record : ('p, 's) identity list;
                        granted_principal : 'p principal }

type route =
| Proceed
| Chat_ask
| Gate_park

type posture =
| No_client
| Native_none
| Native_read
| Native_full

type refusal =
| Unregistered_keeper
| Native_full_keeper
| No_writers
| No_asks
| Asks_inward

type save_result =
| Saved
| Refused of refusal

type 'k table_read =
| Table_rows of 'k rule list
| Table_disabled
| Table_unreadable

type 'k folder_read =
| Folder_files of 'k table_read list
| Folder_unreadable

(** val standing_eqb : standing -> standing -> bool **)

let standing_eqb a b =
  match a with
  | Linked_person ->
    (match b with
     | Linked_person -> true
     | Guest -> false
     | Stranger -> false
     | Bot -> false
     | Web -> false
     | Addon_outside -> false
     | Workspace_file -> false
     | Unknown -> false)
  | Guest ->
    (match b with
     | Linked_person -> false
     | Guest -> true
     | Stranger -> false
     | Bot -> false
     | Web -> false
     | Addon_outside -> false
     | Workspace_file -> false
     | Unknown -> false)
  | Stranger ->
    (match b with
     | Linked_person -> false
     | Guest -> false
     | Stranger -> true
     | Bot -> false
     | Web -> false
     | Addon_outside -> false
     | Workspace_file -> false
     | Unknown -> false)
  | Bot ->
    (match b with
     | Linked_person -> false
     | Guest -> false
     | Stranger -> false
     | Bot -> true
     | Web -> false
     | Addon_outside -> false
     | Workspace_file -> false
     | Unknown -> false)
  | Web ->
    (match b with
     | Linked_person -> false
     | Guest -> false
     | Stranger -> false
     | Bot -> false
     | Web -> true
     | Addon_outside -> false
     | Workspace_file -> false
     | Unknown -> false)
  | Addon_outside ->
    (match b with
     | Linked_person -> false
     | Guest -> false
     | Stranger -> false
     | Bot -> false
     | Web -> false
     | Addon_outside -> true
     | Workspace_file -> false
     | Unknown -> false)
  | Workspace_file ->
    (match b with
     | Linked_person -> false
     | Guest -> false
     | Stranger -> false
     | Bot -> false
     | Web -> false
     | Addon_outside -> false
     | Workspace_file -> true
     | Unknown -> false)
  | Unknown ->
    (match b with
     | Linked_person -> false
     | Guest -> false
     | Stranger -> false
     | Bot -> false
     | Web -> false
     | Addon_outside -> false
     | Workspace_file -> false
     | Unknown -> true)

(** val effect_eqb : effect_kind -> effect_kind -> bool **)

let effect_eqb a b =
  match a with
  | Within ->
    (match b with
     | Within -> true
     | Answers_here -> false
     | Posts_elsewhere -> false
     | Hands_off -> false
     | Persists -> false
     | Writes_outside -> false
     | Sends_to_network -> false
     | Runs_code -> false)
  | Answers_here ->
    (match b with
     | Within -> false
     | Answers_here -> true
     | Posts_elsewhere -> false
     | Hands_off -> false
     | Persists -> false
     | Writes_outside -> false
     | Sends_to_network -> false
     | Runs_code -> false)
  | Posts_elsewhere ->
    (match b with
     | Within -> false
     | Answers_here -> false
     | Posts_elsewhere -> true
     | Hands_off -> false
     | Persists -> false
     | Writes_outside -> false
     | Sends_to_network -> false
     | Runs_code -> false)
  | Hands_off ->
    (match b with
     | Within -> false
     | Answers_here -> false
     | Posts_elsewhere -> false
     | Hands_off -> true
     | Persists -> false
     | Writes_outside -> false
     | Sends_to_network -> false
     | Runs_code -> false)
  | Persists ->
    (match b with
     | Within -> false
     | Answers_here -> false
     | Posts_elsewhere -> false
     | Hands_off -> false
     | Persists -> true
     | Writes_outside -> false
     | Sends_to_network -> false
     | Runs_code -> false)
  | Writes_outside ->
    (match b with
     | Within -> false
     | Answers_here -> false
     | Posts_elsewhere -> false
     | Hands_off -> false
     | Persists -> false
     | Writes_outside -> true
     | Sends_to_network -> false
     | Runs_code -> false)
  | Sends_to_network ->
    (match b with
     | Within -> false
     | Answers_here -> false
     | Posts_elsewhere -> false
     | Hands_off -> false
     | Persists -> false
     | Writes_outside -> false
     | Sends_to_network -> true
     | Runs_code -> false)
  | Runs_code ->
    (match b with
     | Within -> false
     | Answers_here -> false
     | Posts_elsewhere -> false
     | Hands_off -> false
     | Persists -> false
     | Writes_outside -> false
     | Sends_to_network -> false
     | Runs_code -> true)

(** val target_matches :
    ('a1 -> 'a1 -> bool) -> effect_kind -> 'a1 -> (effect_kind * 'a1) option
    -> bool **)

let target_matches same kind destination = function
| Some p ->
  let (current, target) = p in
  (&&) (effect_eqb kind current) (same destination target)
| None -> false

(** val outward : effect_kind -> bool **)

let outward = function
| Within -> false
| Answers_here -> false
| Posts_elsewhere -> true
| Hands_off -> true
| Persists -> true
| Writes_outside -> true
| Sends_to_network -> true
| Runs_code -> true

(** val askable : effect_kind -> bool **)

let askable = function
| Within -> false
| Answers_here -> true
| Posts_elsewhere -> true
| Hands_off -> true
| Persists -> true
| Writes_outside -> true
| Sends_to_network -> true
| Runs_code -> true

(** val mem_standing : standing list -> standing -> bool **)

let mem_standing sts w =
  existsb (standing_eqb w) sts

(** val mem_effect : effect_kind list -> effect_kind -> bool **)

let mem_effect es e =
  existsb (effect_eqb e) es

(** val opt_eqb : ('a1 -> 'a1 -> bool) -> 'a1 option -> 'a1 option -> bool **)

let opt_eqb s_eqb a b =
  match a with
  | Some x -> (match b with
               | Some y -> s_eqb x y
               | None -> false)
  | None -> (match b with
             | Some _ -> false
             | None -> true)

(** val identity_eqb :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) identity ->
    ('a1, 'a2) identity -> bool **)

let identity_eqb p_eqb s_eqb a b =
  match a with
  | Slack_account (t, u) ->
    (match b with
     | Slack_account (t', u') -> (&&) (opt_eqb s_eqb t t') (s_eqb u u')
     | Discord_account _ -> false
     | Masc_person _ -> false
     | Operator_console -> false
     | Bot_app _ -> false
     | Web_domain _ -> false
     | Addon_output (_, _) -> false
     | Workspace -> false
     | Unknown_writer -> false)
  | Discord_account u ->
    (match b with
     | Slack_account (_, _) -> false
     | Discord_account u' -> s_eqb u u'
     | Masc_person _ -> false
     | Operator_console -> false
     | Bot_app _ -> false
     | Web_domain _ -> false
     | Addon_output (_, _) -> false
     | Workspace -> false
     | Unknown_writer -> false)
  | Masc_person p ->
    (match b with
     | Slack_account (_, _) -> false
     | Discord_account _ -> false
     | Masc_person p' -> p_eqb p p'
     | Operator_console -> false
     | Bot_app _ -> false
     | Web_domain _ -> false
     | Addon_output (_, _) -> false
     | Workspace -> false
     | Unknown_writer -> false)
  | Operator_console ->
    (match b with
     | Slack_account (_, _) -> false
     | Discord_account _ -> false
     | Masc_person _ -> false
     | Operator_console -> true
     | Bot_app _ -> false
     | Web_domain _ -> false
     | Addon_output (_, _) -> false
     | Workspace -> false
     | Unknown_writer -> false)
  | Bot_app a1 ->
    (match b with
     | Slack_account (_, _) -> false
     | Discord_account _ -> false
     | Masc_person _ -> false
     | Operator_console -> false
     | Bot_app a2 -> s_eqb a1 a2
     | Web_domain _ -> false
     | Addon_output (_, _) -> false
     | Workspace -> false
     | Unknown_writer -> false)
  | Web_domain d ->
    (match b with
     | Slack_account (_, _) -> false
     | Discord_account _ -> false
     | Masc_person _ -> false
     | Operator_console -> false
     | Bot_app _ -> false
     | Web_domain d' -> s_eqb d d'
     | Addon_output (_, _) -> false
     | Workspace -> false
     | Unknown_writer -> false)
  | Addon_output (pk, o) ->
    (match b with
     | Slack_account (_, _) -> false
     | Discord_account _ -> false
     | Masc_person _ -> false
     | Operator_console -> false
     | Bot_app _ -> false
     | Web_domain _ -> false
     | Addon_output (pk', o') -> (&&) (s_eqb pk pk') (s_eqb o o')
     | Workspace -> false
     | Unknown_writer -> false)
  | Workspace ->
    (match b with
     | Slack_account (_, _) -> false
     | Discord_account _ -> false
     | Masc_person _ -> false
     | Operator_console -> false
     | Bot_app _ -> false
     | Web_domain _ -> false
     | Addon_output (_, _) -> false
     | Workspace -> true
     | Unknown_writer -> false)
  | Unknown_writer ->
    (match b with
     | Slack_account (_, _) -> false
     | Discord_account _ -> false
     | Masc_person _ -> false
     | Operator_console -> false
     | Bot_app _ -> false
     | Web_domain _ -> false
     | Addon_output (_, _) -> false
     | Workspace -> false
     | Unknown_writer -> true)

(** val mem_identity :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> ('a1, 'a2) identity list
    -> ('a1, 'a2) identity -> bool **)

let mem_identity p_eqb s_eqb ids i =
  existsb (identity_eqb p_eqb s_eqb i) ids

(** val principal_eqb :
    ('a1 -> 'a1 -> bool) -> 'a1 principal -> 'a1 principal -> bool **)

let principal_eqb p_eqb a b =
  match a with
  | Person p ->
    (match b with
     | Person q -> p_eqb p q
     | Operator -> false
     | Nobody -> false)
  | Operator ->
    (match b with
     | Person _ -> false
     | Operator -> true
     | Nobody -> false)
  | Nobody ->
    (match b with
     | Person _ -> false
     | Operator -> false
     | Nobody -> true)

(** val same_as :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> 'a1 account_fact) -> 'a1 principal
    -> ('a1, 'a2) identity -> bool **)

let same_as p_eqb fact pr = function
| Slack_account (team, u) ->
  (match team with
   | Some t ->
     (match pr with
      | Person p ->
        (match fact t u with
         | Linked (q, usable) -> if usable then p_eqb p q else false
         | Admitted_guest -> false
         | No_grant -> false
         | Not_read -> false)
      | Operator -> false
      | Nobody -> false)
   | None -> false)
| Discord_account _ -> false
| Masc_person q ->
  (match pr with
   | Person p -> p_eqb p q
   | Operator -> false
   | Nobody -> false)
| Operator_console ->
  (match pr with
   | Person _ -> false
   | Operator -> true
   | Nobody -> false)
| Bot_app _ -> false
| Web_domain _ -> false
| Addon_output (_, _) -> false
| Workspace -> false
| Unknown_writer -> false

(** val operator_identity :
    'a1 managers -> ('a2 -> 'a2 -> 'a1 account_fact) -> ('a1, 'a2) identity
    -> bool **)

let operator_identity who fact = function
| Slack_account (team, u) ->
  (match team with
   | Some t ->
     (match fact t u with
      | Linked (q, usable) -> if usable then who.person_manages q else false
      | Admitted_guest -> false
      | No_grant -> false
      | Not_read -> false)
   | None -> false)
| Discord_account _ -> false
| Masc_person q -> who.person_manages q
| Operator_console -> who.console_manages
| Bot_app _ -> false
| Web_domain _ -> false
| Addon_output (_, _) -> false
| Workspace -> false
| Unknown_writer -> false

(** val own_words :
    ('a1 -> 'a1 -> bool) -> 'a1 managers -> ('a2 -> 'a2 -> 'a1 account_fact)
    -> 'a1 principal -> ('a1, 'a2) identity -> bool **)

let own_words p_eqb mgr fact pr i =
  (||) (same_as p_eqb fact pr i) (operator_identity mgr fact i)

(** val standing_of :
    ('a1 -> 'a1 -> bool) -> 'a1 managers -> ('a2 -> 'a2 -> 'a1 account_fact)
    -> 'a1 principal -> ('a1, 'a2) identity -> standing option **)

let standing_of p_eqb mgr fact pr i =
  if own_words p_eqb mgr fact pr i
  then None
  else Some
         (match i with
          | Slack_account (team, u) ->
            (match team with
             | Some t ->
               (match fact t u with
                | Linked (_, usable) ->
                  if usable then Linked_person else Stranger
                | Admitted_guest -> Guest
                | No_grant -> Stranger
                | Not_read -> Unknown)
             | None -> Unknown)
          | Discord_account _ -> Stranger
          | Masc_person _ -> Linked_person
          | Operator_console -> Linked_person
          | Bot_app _ -> Bot
          | Web_domain _ -> Web
          | Addon_output (_, _) -> Addon_outside
          | Workspace -> Workspace_file
          | Unknown_writer -> Unknown)

(** val standings :
    ('a1 -> 'a1 -> bool) -> 'a1 managers -> ('a2 -> 'a2 -> 'a1 account_fact)
    -> 'a1 principal -> ('a1, 'a2) identity list -> standing list **)

let standings p_eqb mgr =
  let rec standings0 fact pr = function
  | [] -> []
  | i :: rest ->
    (match standing_of p_eqb mgr fact pr i with
     | Some s -> s :: (standings0 fact pr rest)
     | None -> standings0 fact pr rest)
  in standings0

(** val rules_for :
    ('a1 -> 'a1 -> bool) -> 'a1 -> 'a1 rule list -> 'a1 rule list **)

let rules_for k_eqb k rs =
  filter (fun r -> k_eqb r.rule_keeper k) rs

(** val rule_matches : standing list -> effect_kind -> 'a1 rule -> bool **)

let rule_matches sts e r =
  (&&) (existsb (mem_standing sts) r.rule_writers) (mem_effect r.rule_ask e)

(** val rule_asks : effect_kind -> 'a1 rule -> bool **)

let rule_asks e r =
  mem_effect r.rule_ask e

(** val decide :
    ('a1 -> 'a1 -> bool) -> ('a3 -> 'a3 -> bool) -> 'a1 managers -> 'a3 ->
    'a3 rules_state -> ('a1, 'a2) record_state -> ('a2 -> 'a2 -> 'a1
    account_fact) -> 'a1 principal -> effect_kind -> verdict **)

let decide p_eqb k_eqb mgr k rules record fact pr e =
  match rules with
  | Rules_read rs ->
    if askable e
    then (match record with
          | Recorded ids ->
            if existsb (rule_matches (standings p_eqb mgr fact pr ids) e)
                 (rules_for k_eqb k rs)
            then Ask
            else Run
          | Unrecorded ->
            if existsb (rule_asks e) (rules_for k_eqb k rs) then Ask else Run)
    else Run
  | Rules_unread ->
    if outward e
    then (match record with
          | Recorded ids ->
            (match standings p_eqb mgr fact pr ids with
             | [] -> Run
             | _ :: _ -> Ask)
          | Unrecorded -> Ask)
    else Run

(** val unread_account :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> 'a1 account_fact) -> 'a1 principal
    -> ('a1, 'a2) identity -> bool **)

let unread_account p_eqb fact pr i =
  (&&) (negb (same_as p_eqb fact pr i))
    (match i with
     | Slack_account (team, u) ->
       (match team with
        | Some t ->
          (match fact t u with
           | Linked (_, _) -> false
           | Admitted_guest -> false
           | No_grant -> false
           | Not_read -> true)
        | None -> true)
     | Discord_account _ -> false
     | Masc_person _ -> false
     | Operator_console -> false
     | Bot_app _ -> false
     | Web_domain _ -> false
     | Addon_output (_, _) -> false
     | Workspace -> false
     | Unknown_writer -> false)

(** val needs_person : 'a3 rules_state -> ('a1, 'a2) record_state -> bool **)

let needs_person rules record =
  match rules with
  | Rules_read _ ->
    (match record with
     | Recorded _ -> false
     | Unrecorded -> true)
  | Rules_unread ->
    (match record with
     | Recorded _ -> true
     | Unrecorded -> true)

(** val unread_account_asks :
    ('a1 -> 'a1 -> bool) -> ('a3 -> 'a3 -> bool) -> 'a3 -> 'a3 rules_state ->
    ('a1, 'a2) record_state -> ('a2 -> 'a2 -> 'a1 account_fact) -> 'a1
    principal -> effect_kind -> bool **)

let unread_account_asks p_eqb k_eqb k rules record fact pr e =
  (&&) (askable e)
    (match rules with
     | Rules_read rs ->
       (match record with
        | Recorded ids ->
          (&&) (existsb (unread_account p_eqb fact pr) ids)
            (existsb (rule_asks e) (rules_for k_eqb k rs))
        | Unrecorded -> false)
     | Rules_unread ->
       (match record with
        | Recorded _ -> false
        | Unrecorded -> false))

(** val answered_by :
    ('a1 -> 'a1 -> bool) -> ('a3 -> 'a3 -> bool) -> 'a1 managers -> bool ->
    'a3 -> 'a3 rules_state -> ('a1, 'a2) record_state -> ('a2 -> 'a2 -> 'a1
    account_fact) -> 'a1 principal -> effect_kind -> answerer **)

let answered_by p_eqb k_eqb mgr judge_on k rules record fact pr e =
  if unread_account_asks p_eqb k_eqb k rules record fact pr e
  then if judge_on then Asks_judge else Asks_person
  else (match decide p_eqb k_eqb mgr k rules record fact pr e with
        | Run -> No_question
        | Ask ->
          if needs_person rules record
          then Asks_person
          else if judge_on then Asks_judge else Asks_person)

(** val carried : ('a1, 'a2) record_state -> ('a1, 'a2) identity list **)

let carried = function
| Recorded ids -> ids
| Unrecorded -> Unknown_writer :: []

(** val tool_effect : ('a1, 'a2) tool_ref -> effect_kind **)

let tool_effect = function
| Known (e, _) -> e
| Unresolved -> Writes_outside

(** val tool_writers : ('a1, 'a2) tool_ref -> ('a1, 'a2) identity list **)

let tool_writers = function
| Known (_, ws) -> ws
| Unresolved -> Unknown_writer :: []

(** val command_writers : bool -> bool -> ('a1, 'a2) identity list **)

let command_writers offline stored_stdin =
  if offline
  then Workspace :: (if stored_stdin then Unknown_writer :: [] else [])
  else Unknown_writer :: []

(** val entry_writers : ('a1, 'a2) entry -> ('a1, 'a2) identity list **)

let entry_writers = function
| Installed -> []
| Spoken i -> i :: []
| Embedded ids -> ids
| Host_signal answered -> answered
| Carried_row stamp ->
  (match stamp with
   | Some ids -> ids
   | None -> Unknown_writer :: [])
| Tool_result t -> tool_writers t
| Native_runtime_start -> Unknown_writer :: []

(** val addon_effect : bool -> bool -> effect_kind **)

let addon_effect operator_owned named_read =
  if (&&) operator_owned named_read then Within else Writes_outside

(** val poster_of : bool -> bool -> bool -> poster **)

let poster_of own marked webhook =
  if own then This_bot else if (||) marked webhook then App else Account

(** val discord_writer : (poster * 'a2) option -> ('a1, 'a2) identity **)

let discord_writer = function
| Some p ->
  let (p0, u) = p in
  (match p0 with
   | This_bot -> Bot_app u
   | App -> Bot_app u
   | Account -> Discord_account u)
| None -> Unknown_writer

(** val handed_as :
    ('a2 -> 'a2 -> 'a1 account_fact) -> ('a1, 'a2) identity -> ('a1, 'a2)
    identity **)

let handed_as known i = match i with
| Slack_account (team, u) ->
  (match team with
   | Some t ->
     (match known t u with
      | Linked (q, usable) -> if usable then Masc_person q else i
      | Admitted_guest -> i
      | No_grant -> i
      | Not_read -> i)
   | None -> i)
| Discord_account _ -> i
| Masc_person _ -> i
| Operator_console -> i
| Bot_app _ -> i
| Web_domain _ -> i
| Addon_output (_, _) -> i
| Workspace -> i
| Unknown_writer -> i

(** val handed_record :
    ('a2 -> 'a2 -> 'a1 account_fact) -> ('a1, 'a2) record_state -> ('a1, 'a2)
    identity list **)

let handed_record known r =
  map (handed_as known) (carried r)

(** val addon_writers : ('a2 * 'a2) list -> ('a1, 'a2) identity list **)

let addon_writers outputs =
  Unknown_writer :: (map (fun o -> Addon_output ((fst o), (snd o))) outputs)

(** val principal_of : 'a1 speaker -> 'a1 principal **)

let principal_of = function
| Dashboard (sender, accountless) ->
  (match sender with
   | Some p -> Person p
   | None -> if accountless then Operator else Nobody)
| Linked_channel_person p -> Person p
| Unverified_channel_person -> Nobody
| Agent_session -> Nobody
| Keeper_sender c -> c
| Autonomous_wake personal_owner ->
  (match personal_owner with
   | Some p -> Person p
   | None -> Nobody)
| Schedule_tick c -> c
| Resumed c -> c

(** val speaker_of : 'a1 option -> 'a1 input_speaker -> 'a1 speaker **)

let speaker_of owner = function
| Owner_spoke (verified, accountless) ->
  (match owner with
   | Some o -> Dashboard ((Some o), false)
   | None -> Dashboard (verified, accountless))
| Account_spoke allowed ->
  (match owner with
   | Some o -> Linked_channel_person o
   | None ->
     (match allowed with
      | Some p -> Linked_channel_person p
      | None -> Unverified_channel_person))
| Guest_spoke -> Unverified_channel_person
| Keeper_spoke -> Keeper_sender Nobody
| Session_spoke -> Agent_session
| Host_woke -> Autonomous_wake owner
| Host_resumed ->
  Resumed (match owner with
           | Some o -> Person o
           | None -> Nobody)

(** val asking_writers :
    ('a1 -> 'a1 -> bool) -> 'a1 managers -> ('a2 -> 'a2 -> 'a1 account_fact)
    -> 'a1 principal -> ('a1, 'a2) identity list -> ('a1, 'a2) identity list **)

let asking_writers p_eqb mgr fact pr ids =
  filter (fun i -> negb (own_words p_eqb mgr fact pr i)) ids

(** val grant_applies :
    ('a1 -> 'a1 -> bool) -> ('a2 -> 'a2 -> bool) -> 'a1 managers -> ('a2 ->
    'a2 -> 'a1 account_fact) -> ('a1, 'a2) grant -> ('a1, 'a2) record_state
    -> 'a1 principal -> bool **)

let grant_applies p_eqb s_eqb mgr fact g now pr =
  match now with
  | Recorded ids ->
    (&&) (principal_eqb p_eqb g.granted_principal pr)
      (forallb (mem_identity p_eqb s_eqb g.granted_record)
        (asking_writers p_eqb mgr fact pr ids))
  | Unrecorded -> false

(** val answer_accepted :
    'a1 managers -> ('a2 -> 'a2 -> 'a1 account_fact) -> ('a1, 'a2)
    record_state -> ('a1, 'a2) identity -> bool **)

let answer_accepted mgr fact record a =
  match record with
  | Recorded _ ->
    (match a with
     | Slack_account (_, _) -> operator_identity mgr fact a
     | Discord_account _ -> operator_identity mgr fact a
     | Masc_person _ -> operator_identity mgr fact a
     | Operator_console -> false
     | Bot_app _ -> operator_identity mgr fact a
     | Web_domain _ -> operator_identity mgr fact a
     | Addon_output (_, _) -> operator_identity mgr fact a
     | Workspace -> operator_identity mgr fact a
     | Unknown_writer -> operator_identity mgr fact a)
  | Unrecorded -> false

(** val save_check : bool -> posture -> 'a1 rule -> save_result **)

let save_check registered p r =
  if negb registered
  then Refused Unregistered_keeper
  else (match p with
        | No_client ->
          (match r.rule_writers with
           | [] -> Refused No_writers
           | _ :: _ ->
             (match r.rule_ask with
              | [] -> Refused No_asks
              | _ :: _ ->
                if forallb askable r.rule_ask
                then Saved
                else Refused Asks_inward))
        | Native_none ->
          (match r.rule_writers with
           | [] -> Refused No_writers
           | _ :: _ ->
             (match r.rule_ask with
              | [] -> Refused No_asks
              | _ :: _ ->
                if forallb askable r.rule_ask
                then Saved
                else Refused Asks_inward))
        | Native_read ->
          (match r.rule_writers with
           | [] -> Refused No_writers
           | _ :: _ ->
             (match r.rule_ask with
              | [] -> Refused No_asks
              | _ :: _ ->
                if forallb askable r.rule_ask
                then Saved
                else Refused Asks_inward))
        | Native_full -> Refused Native_full_keeper)

(** val row_shape_ok : 'a1 rule -> bool **)

let row_shape_ok r =
  match r.rule_writers with
  | [] -> false
  | _ :: _ ->
    (match r.rule_ask with
     | [] -> false
     | _ :: _ -> forallb askable r.rule_ask)

(** val read_tables : 'a1 table_read list -> 'a1 rules_state **)

let read_tables files =
  let rec read_tables0 = function
  | [] -> Rules_read []
  | t :: rest ->
    (match t with
     | Table_rows rows ->
       if forallb row_shape_ok rows
       then (match read_tables0 rest with
             | Rules_read rs -> Rules_read (app rows rs)
             | Rules_unread -> Rules_unread)
       else Rules_unread
     | Table_disabled -> read_tables0 rest
     | Table_unreadable -> Rules_unread)
  in read_tables0 files

(** val read_rules : 'a1 folder_read -> 'a1 rules_state **)

let read_rules = function
| Folder_files files -> read_tables files
| Folder_unreadable -> Rules_unread

(** val route_of : bool -> verdict -> route **)

let route_of chat_gate = function
| Run -> Proceed
| Ask -> if chat_gate then Chat_ask else Gate_park

type verification =
| Slack_verification
| Authority_snapshot

type reviewer_status =
| Authorized
| Unauthorized
| Verification_pending of verification
| Obsolete

type claim_purpose =
| Answer_waiter
| Retire_waiter

type review_plan =
| Decline_reviewer
| Defer_review
| Consult_timeout
| Try_claim of claim_purpose

(** val plan_review : reviewer_status option -> review_plan **)

let plan_review = function
| Some r ->
  (match r with
   | Authorized -> Try_claim Answer_waiter
   | Unauthorized -> Decline_reviewer
   | Verification_pending _ -> Defer_review
   | Obsolete -> Try_claim Retire_waiter)
| None -> Consult_timeout

(** val may_take_waiter : review_plan -> bool -> bool **)

let may_take_waiter plan same_waiter =
  match plan with
  | Decline_reviewer -> false
  | Defer_review -> false
  | Consult_timeout -> false
  | Try_claim _ -> same_waiter

type connector_selection =
| No_connector_cable
| All_channel_writers
| Selected_writers of standing list

type connector_choice =
| Ordinary_route
| Path_required
| Test_gate

(** val choose_connector :
    bool -> connector_selection -> standing -> connector_choice **)

let choose_connector required selection writer =
  let missing = if required then Path_required else Ordinary_route in
  (match selection with
   | No_connector_cable -> missing
   | All_channel_writers -> Test_gate
   | Selected_writers writers ->
     if mem_standing writers writer then Test_gate else missing)

type answer_route =
| Goes_direct
| Passes_cable

(** val answer_route_of :
    bool -> connector_selection -> standing -> bool -> bool -> bool ->
    answer_route **)

let answer_route_of required selection writer gated reviewed authorized =
  match choose_connector required selection writer with
  | Ordinary_route -> Goes_direct
  | Path_required -> Passes_cable
  | Test_gate ->
    if (||) ((||) ((||) required gated) reviewed) (negb authorized)
    then Passes_cable
    else Goes_direct

type landing =
| In_the_conversation
| Beside_it
| In_another_channel

(** val landing_of : bool -> bool -> landing **)

let landing_of same_address same_channel =
  if same_address
  then In_the_conversation
  else if same_channel then Beside_it else In_another_channel

(** val landing_effect : landing -> effect_kind **)

let landing_effect = function
| In_the_conversation -> Answers_here
| Beside_it -> Posts_elsewhere
| In_another_channel -> Posts_elsewhere

(** val asks_answer_cable : landing -> bool **)

let asks_answer_cable = function
| In_the_conversation -> true
| Beside_it -> true
| In_another_channel -> false
