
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

type dispatch_outcome =
| Outcome_handled
| Outcome_no_handler

(** val all_dispatch_outcomes : dispatch_outcome list **)

let all_dispatch_outcomes =
  Outcome_handled :: (Outcome_no_handler :: [])

(** val outcome_of_option : 'a1 option -> dispatch_outcome **)

let outcome_of_option = function
| Some _ -> Outcome_handled
| None -> Outcome_no_handler

type tool_surface =
| Surface_mcp
| Surface_keeper
| Surface_internal

(** val all_tool_surfaces : tool_surface list **)

let all_tool_surfaces =
  Surface_mcp :: (Surface_keeper :: (Surface_internal :: []))

type observer_owner =
| Dispatch_here
| Keeper_bridge

(** val observer_for_surface : tool_surface -> observer_owner **)

let observer_for_surface = function
| Surface_mcp -> Dispatch_here
| Surface_keeper -> Keeper_bridge
| Surface_internal -> Dispatch_here

type ('a, 'r) pre_hook_decision =
| Hook_pass
| Hook_proceed of 'a
| Hook_reject of 'r

(** val sample_pre_hook_decisions :
    'a1 -> 'a2 -> ('a1, 'a2) pre_hook_decision list **)

let sample_pre_hook_decisions sample_arg sample_err =
  Hook_pass :: ((Hook_proceed sample_arg) :: ((Hook_reject sample_err) :: []))

(** val run_pre_hook_chain :
    ('a3 -> 'a1 -> ('a1, 'a2) pre_hook_decision) -> 'a1 -> 'a3 list -> 'a2
    option * 'a1 **)

let rec run_pre_hook_chain eval_hook current_args = function
| [] -> (None, current_args)
| hook :: rest ->
  (match eval_hook hook current_args with
   | Hook_pass -> run_pre_hook_chain eval_hook current_args rest
   | Hook_proceed next_args -> run_pre_hook_chain eval_hook next_args rest
   | Hook_reject err -> ((Some err), current_args))

(** val select_handler : 'a1 option -> 'a1 -> 'a1 **)

let select_handler direct tag =
  match direct with
  | Some h -> h
  | None -> tag

(** val execute_selected :
    'a2 option -> ('a3 -> 'a1 -> ('a1, 'a2) pre_hook_decision) -> 'a3 list ->
    'a1 -> ('a1 -> 'a2 option) -> 'a2 option * dispatch_outcome **)

let execute_selected before_arguments eval_hook hooks initial_args run =
  let res =
    match before_arguments with
    | Some refusal -> Some refusal
    | None ->
      let (o, prepared) = run_pre_hook_chain eval_hook initial_args hooks in
      (match o with
       | Some err -> Some err
       | None -> run prepared)
  in
  (res, (outcome_of_option res))

(** val execute_dispatch_core :
    ('a3 -> 'a1 -> ('a1, 'a2) pre_hook_decision) -> 'a3 list -> 'a1 -> ('a1
    -> 'a2) option -> 'a2 option * dispatch_outcome **)

let execute_dispatch_core eval_hook hooks initial_args run_handler =
  execute_selected None eval_hook hooks initial_args (fun prepared ->
    match run_handler with
    | Some f -> Some (f prepared)
    | None -> None)

type response_stop_class =
| Stop_tool_use
| End_turn
| Max_tokens
| Stop_sequence
| Refusal
| Content_filter
| Repetition_truncation
| Pause_turn
| Compaction
| Context_window_exceeded
| Unmatched_tool_calls
| Unknown_stop

(** val all_response_stop_classes : response_stop_class list **)

let all_response_stop_classes =
  Stop_tool_use :: (End_turn :: (Max_tokens :: (Stop_sequence :: (Refusal :: (Content_filter :: (Repetition_truncation :: (Pause_turn :: (Compaction :: (Context_window_exceeded :: (Unmatched_tool_calls :: (Unknown_stop :: [])))))))))))

(** val tool_execution_admitted : response_stop_class -> bool **)

let tool_execution_admitted = function
| Stop_tool_use -> true
| End_turn -> false
| Max_tokens -> false
| Stop_sequence -> false
| Refusal -> false
| Content_filter -> false
| Repetition_truncation -> false
| Pause_turn -> false
| Compaction -> false
| Context_window_exceeded -> false
| Unmatched_tool_calls -> false
| Unknown_stop -> false

type scope_end =
| Provider_stopped of response_stop_class
| Cut_off

(** val keeps_tool_row : bool -> scope_end -> bool **)

let keeps_tool_row ran how =
  if ran
  then true
  else (match how with
        | Provider_stopped reason -> tool_execution_admitted reason
        | Cut_off -> false)

(** val rows_after :
    ('a1 -> bool) -> ('a1 -> bool) -> scope_end -> 'a1 list -> 'a1 list **)

let rows_after ran ended how rows =
  filter (fun one ->
    if ended one then keeps_tool_row (ran one) how else true) rows

(** val rows_owed :
    ('a2 -> 'a2 -> bool) -> 'a2 list -> ('a1 * 'a2 option) list ->
    ('a1 * 'a2) list **)

let rec rows_owed same held = function
| [] -> []
| p :: rest ->
  let (one, o) = p in
  (match o with
   | Some ran ->
     if existsb (same ran) held
     then rows_owed same held rest
     else (one, ran) :: (rows_owed same (ran :: held) rest)
   | None -> rows_owed same held rest)
