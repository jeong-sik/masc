type item =
  | Question of
      { ask_id : string
      ; keeper_name : string
      ; prompts : string list
      }
  | Installation_question of
      { declaration_id : string
      ; ask_id : string
      ; title : string
      ; count : int
      }
  | Held_tool_call of
      { approval_id : string
      ; keeper_name : string
      ; tool_name : string
      }
  | Gate_request of
      { approval_id : string
      ; keeper_name : string
      ; tool_name : string
      ; reason : Keeper_gate_person.reason
      }
  | Goal_confirmation of
      { goal_id : string
      ; title : string
      }

type source =
  | Questions
  | Installation_questions
  | Held_tool_calls
  | Gate_requests
  | Goal_confirmations

let sources = [ Questions; Installation_questions; Held_tool_calls; Gate_requests; Goal_confirmations ]

let source_name = function
  | Questions -> "questions"
  | Installation_questions -> "installation questions"
  | Held_tool_calls -> "held tool calls"
  | Gate_requests -> "Gate requests"
  | Goal_confirmations -> "Goal confirmations"
;;

(* [read entry] for each entry whose wait is pushed, in order: the dashboard's
   rows say the same of each wait. *)
let pushed_entries ~wait ~read entries =
  let open Result.Syntax in
  List.fold_left
    (fun found entry ->
       let* found = found in
       let+ pushed = Operator_wait_push.pushed (wait entry) in
       if pushed then List.rev_append (read entry) found else found)
    (Ok [])
    entries
  |> Result.map List.rev
;;

let open_question ~keeper_name (ask_id, ((ask : Keeper_ask.ask), resolution)) =
  match resolution with
  | Keeper_ask.Open ->
    Some
      (Question
         { ask_id
         ; keeper_name
         ; prompts =
             List.map (fun (question : Keeper_ask.question) -> question.prompt) ask.questions
         })
  | Keeper_ask.Answered_by _ | Keeper_ask.Withdrawn_because _ -> None
;;

let questions ~base_path =
  let open Result.Syntax in
  let* logs =
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      Keeper_ask_store.discover_rows_result ~base_path)
    |> Result.map_error Keeper_ask_store.read_error_to_string
  in
  let* owned =
    List.fold_left
      (fun owned log ->
         let* owned = owned in
         match log with
         | Keeper_ask_store.Canonical_rows { keeper_name; rows } ->
           Ok ((keeper_name, rows) :: owned)
         | Keeper_ask_store.Unreadable_log error ->
           Error (Keeper_ask_store.read_error_to_string error))
      (Ok []) logs
  in
  pushed_entries (List.rev owned)
    ~wait:(fun (keeper_name, _) -> Operator_wait_push.Keepers_wait keeper_name)
    ~read:(fun (keeper_name, rows) ->
    List.filter_map (open_question ~keeper_name) rows)
;;

(* An installation asks the operator even when it also names a Keeper. A
   desktop or push notice can be visible before the screen is unlocked. *)
let installation_questions ~config =
  let open Result.Syntax in
  let+ groups =
    Lane_addon_host_cycle.installation_questions ~config
      ~reader:{ Lane_addon_visibility.access = Lane_addon_sources.Operator_configuration;
                keeper_caller = Keeper_access.Unresolved_turn } in
  List.concat_map (fun (group : Lane_addon_host_cycle.question_group) ->
    List.filter_map (fun (ask_id, ((ask : Lane_addon_asks.ask), resolution)) ->
      match resolution with
      | Keeper_ask.Open -> Some (Installation_question
          { declaration_id = group.declaration_id; ask_id; title = ask.title; count = List.length ask.questions })
      | Keeper_ask.Answered_by _ | Keeper_ask.Withdrawn_because _ -> None) group.rows) groups
;;

let held_tool_calls ~base_path =
  Keeper_tool_approval_registry.pending ~base_path (Keeper_tool_approval_registry.shared ())
  |> pushed_entries
       ~wait:(fun (held : Keeper_tool_approval_registry.pending) ->
         Operator_wait_push.Keepers_wait held.keeper_name)
       ~read:(fun (held : Keeper_tool_approval_registry.pending) ->
         [ Held_tool_call
             { approval_id = held.approval_id
             ; keeper_name = held.keeper_name
             ; tool_name = held.tool_name
             }
         ])
;;

let gate_requests ~base_path =
  let open Result.Syntax in
  let* rows =
    Keeper_approval_queue.list_pending_entries_for_workspace ~base_path
    |> Result.map_error Keeper_approval_queue_result.storage_error_to_string
  in
  let waiting_reason = Keeper_gate_person.waiting_reason ~base_path in
  rows
  |> List.map (fun row -> row, waiting_reason row)
  |> pushed_entries
       ~wait:(fun ((row : Keeper_approval_queue_rules_types.pending_approval), reason) ->
         Operator_wait_push.Gate_request
           { keeper_name = row.keeper_name; waits_for_person = Option.is_some reason })
       ~read:(fun ((row : Keeper_approval_queue_rules_types.pending_approval), reason) ->
         match reason with
         | None -> []
         | Some reason ->
           [ Gate_request
               { approval_id = row.id
               ; keeper_name = row.keeper_name
               ; tool_name = Keeper_gate_types.called_tool ~operation:row.tool_name ~input:row.input
               ; reason
               }
           ])
;;

let goal_confirmations ~config =
  let open Result.Syntax in
  let* pushed = Operator_wait_push.pushed Operator_wait_push.Goal_confirmation in
  if not pushed
  then Ok []
  else
    Domain_pool_ref.submit_io_or_inline ~name:__FUNCTION__ (fun () ->
      Goal_store.list_goals_result config ~phase:Goal_phase.Awaiting_confirmation ())
    |> Result.map_error Goal_store.unavailable_to_string
    |> Result.map
         (List.map (fun (goal : Goal_store.goal) ->
            Goal_confirmation { goal_id = goal.id; title = goal.title }))
;;

let current ~(config : Workspace.config) source =
  let base_path = config.base_path in
  match source with
  | Questions -> questions ~base_path
  | Installation_questions -> installation_questions ~config
  | Held_tool_calls -> held_tool_calls ~base_path
  | Gate_requests -> gate_requests ~base_path
  | Goal_confirmations -> goal_confirmations ~config
;;

let screen = function
  | Installation_question { declaration_id; ask_id; _ } ->
    let key = Yojson.Safe.to_string (`List [`String declaration_id; `String ask_id]) in
    Dashboard_link.(Inbox_item (Addon_questions, key))
  | Question { ask_id; keeper_name = (_ : string); prompts = (_ : string list) } ->
    Dashboard_link.(Inbox_item (Questions, ask_id))
  | Held_tool_call { approval_id; keeper_name = (_ : string); tool_name = (_ : string) } ->
    Dashboard_link.(Inbox_item (Tool_approvals, approval_id))
  | Gate_request { approval_id; _ } ->
    Dashboard_link.(Inbox_item (Channel_gate, approval_id))
  | Goal_confirmation { goal_id; title = (_ : string) } ->
    Dashboard_link.(Inbox_item (Goal_confirmations, goal_id))
;;

let inbox_path item = Dashboard_link.route (screen item)

type change =
  | Began of item
  | Ended of item

let gate_reason = function
  | Gate_request { reason; _ } -> Some reason
  | Question _ | Installation_question _ | Held_tool_call _ | Goal_confirmation _ -> None
;;

let changes ~before ~after =
  (* A read can span several queue changes and miss the judge in flight.
     The reason decides whether to announce again. The path alone decides
     whether to withdraw, so a replacement never removes its own notice. *)
  let at_same_path items item =
    let path = inbox_path item in
    List.find_opt (fun other -> String.equal path (inbox_path other)) items
  in
  let began item =
    match at_same_path before item with
    | Some old when gate_reason old = gate_reason item -> None
    | Some _ | None -> Some (Began item)
  in
  let ended item =
    match at_same_path after item with
    | Some _ -> None
    | None -> Some (Ended item)
  in
  List.filter_map began after @ List.filter_map ended before
;;

let source_of_item = function
  | Installation_question _ -> Installation_questions
  | Question { ask_id = (_ : string); keeper_name = (_ : string); prompts = (_ : string list) } ->
    Questions
  | Held_tool_call { approval_id = (_ : string); keeper_name = (_ : string); tool_name = (_ : string) }
    -> Held_tool_calls
  | Gate_request _ -> Gate_requests
  | Goal_confirmation { goal_id = (_ : string); title = (_ : string) } -> Goal_confirmations
;;

(* [HitlSourceKey] in dashboard/src/shell/shell-state.ts. *)
let dashboard_source = function
  | Questions -> "asks"
  | Installation_questions -> "addon_asks"
  | Held_tool_calls -> "approvals"
  | Gate_requests -> "gate"
  | Goal_confirmations -> "planning"
;;

(* One notice slot per wait, so the end of a wait takes away its own notice. *)
let topic item = Digest.to_hex (Digest.string (inbox_path item))
let group item = "masc-waiting-" ^ topic item

let subtitle = function
  | Installation_question { title; _ } -> title
  | Question { keeper_name; ask_id = (_ : string); prompts = (_ : string list) } ->
    "Question from " ^ keeper_name
  | Held_tool_call { keeper_name; approval_id = (_ : string); tool_name = (_ : string) } ->
    "Tool approval for " ^ keeper_name
  | Gate_request { keeper_name; _ } ->
    "Gate approval for " ^ keeper_name
  | Goal_confirmation { goal_id = (_ : string); title = (_ : string) } -> "Goal to confirm"
;;

let message = function
  | Installation_question { count; _ } -> Printf.sprintf "질문 %d개가 도착했어요." count
  | Question { prompts; ask_id = (_ : string); keeper_name = (_ : string) } ->
    String.concat " / " prompts
  | Held_tool_call { tool_name; _ }
  | Gate_request { tool_name; reason = Queued; _ } ->
    tool_name ^ " waits for your decision"
  | Gate_request { tool_name; reason = Human_required; _ } ->
    "The Auto Judge handed " ^ tool_name ^ " to you for review"
  | Gate_request { tool_name; reason = Blocked; _ } ->
    "Automatic review of " ^ tool_name ^ " is blocked. Check the Inbox."
  | Goal_confirmation { title; goal_id = (_ : string) } -> title
;;

type notice =
  { path : string
  ; title : string
  ; body : string
  ; topic : string
  }

let notice item =
  { path = inbox_path item; title = subtitle item; body = message item; topic = topic item }
;;

let tell_operator = function
  | Began item ->
    let { title; body; path = (_ : string); topic = (_ : string) } = notice item in
    Notify.notify_operator ~group:(group item) ~screen:(screen item) ~subtitle:title ~message:body
      ~sound:true
  | Ended item -> Notify.withdraw_operator_notice ~group:(group item)
;;

(* The list a server input says may have changed. A Gate mode decides which
   queued rows wait for a person. *)
let source_of_input : Server_observation_input.t -> source option = function
  | Keeper { change = Asks; keeper = (_ : string) } -> Some Questions
  | Keeper { change = Tool_approval_waits; keeper = (_ : string) } -> Some Held_tool_calls
  | Gate (Approvals | Mode | External_mode) -> Some Gate_requests
  | Store Goals -> Some Goal_confirmations
  | Gate (Installation_asks _) -> Some Installation_questions
  | Keeper
      { change =
          ( Phase _ | Composite | Row | Turn | Turn_preview | Chat
          | Async_requests | Tool_approval_mode | Event_queue
          | Waiting_inventory _ )
      ; keeper = (_ : string)
      }
  | Gate Rules
  | Store
      ( Schedule | Runtime_config | Skill_catalog | Lane_addon_exports | Tools )
  | Dataset _
  | Every_keeper_row
  | Chat_operation _
  | Connector _
  | Agent_core _
  | Telemetry_sample
  | Telemetry_gap
  | Keeper_tool_call _
  | Keeper_approval_audit _
  | Workspace_agent_signal _ -> None
;;

(* A fiber of its own for each teller: a notifier that runs to its bound
   holds back neither the next read nor another teller. *)
let queue_for ~sw teller =
  let told = Eio.Stream.create max_int in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec tell_next () =
      (match teller (Eio.Stream.take told) with
       | () -> ()
       | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
       | exception exn ->
         Log.Server.warn "operator waiting: telling the operator failed: %s"
           (Printexc.to_string exn));
      tell_next ()
    in
    tell_next ());
  Eio.Stream.add told
;;

let install ~sw ~(config : Workspace.config) ~tellers =
  let read source =
    let unread detail =
      Log.Server.warn "operator waiting: %s unread: %s" (source_name source) detail;
      None
    in
    match current ~config source with
    | Ok items -> Some items
    | Error detail -> unread detail
    | exception (Eio.Cancel.Cancelled _ as exn) -> raise exn
    | exception exn -> unread (Printexc.to_string exn)
  in
  let queues = List.map (queue_for ~sw) tellers in
  let tell change = List.iter (fun add -> add change) queues in
  (* One pending wake per list: changes announced while it is read are read
     together next. An input arrives on the domain that published it and must
     not block, so the check and the add are one step. *)
  let wakes = List.map (fun source -> source, Eio.Stream.create 1) sources in
  let wake_mu = Stdlib.Mutex.create () in
  let wake source =
    List.iter
      (fun (watched, pending) ->
         if watched = source then
           Stdlib.Mutex.protect wake_mu (fun () ->
             if Eio.Stream.is_empty pending then Eio.Stream.add pending ()))
      wakes
  in
  Server_observation_input.subscribe ~sw ~base_path:config.base_path (fun input ->
    Option.iter wake (source_of_input input));
  List.iter
    (fun (source, pending) ->
       let rec watch before =
         Eio.Stream.take pending;
         let after = Option.value (read source) ~default:before in
         List.iter tell (changes ~before ~after);
         watch after
       in
       let at_start = Option.value (read source) ~default:[] in
       Eio.Fiber.fork_daemon ~sw (fun () -> watch at_start))
    wakes
;;
