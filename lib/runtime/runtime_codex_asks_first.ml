include Runtime_codex_asks_first_types

type heard_tool =
  { tool : string
  ; heard_as : string
  }

type admitted = { heard : heard_tool list }

let heard_tools admitted = admitted.heard

(* --- reading the observation --- *)

type call_key = call_place * string

let place_of_site = function
  | Inside_exec (Threw | Returned | Unread) -> In_exec
  | Top_level { answered = _ } -> At_top_level
;;

let key_of call : call_key = place_of_site call.site, call.called
let uniq names = List.sort_uniq String.compare names
let minus left right = List.filter (fun name -> not (List.mem name right)) left
let blank text = String.equal (String.trim text) ""

let rec distinct = function
  | [] -> []
  | name :: rest ->
    name :: distinct (List.filter (fun other -> not (String.equal other name)) rest)
;;

(* Every item that comes again after its first place. *)
let repeated items =
  let rec go seen = function
    | [] -> []
    | item :: rest -> if List.mem item seen then item :: go seen rest else go (item :: seen) rest
  in
  go [] items
;;

let exec_declared declared =
  List.exists
    (function
      | Named_tool name ->
        (match session_tool_of_name name with
         | Some Exec -> true
         | Some Wait | None -> false)
      | Unnamed_tool _ -> false)
    declared
;;

let calls_to_make declared exec : call_key list =
  let beside_exec = exec_declared declared in
  let top =
    List.filter_map
      (function
        | Named_tool name ->
          (match session_tool_of_name name with
           | Some Exec -> None
           | Some Wait -> if beside_exec then None else Some (At_top_level, name)
           | None -> Some (At_top_level, name))
        | Unnamed_tool _ -> None)
      declared
  in
  let inside =
    match exec with
    | None -> []
    | Some view -> List.map (fun name -> In_exec, name) view.tool_names
  in
  List.sort_uniq compare (top @ inside)
;;

(* [every] is false for a run that calls only some of the names. *)
let coverage ~run ~every ~expected calls =
  let made = List.map key_of calls in
  let not_called =
    if every then List.filter (fun key -> not (List.mem key made)) expected else []
  in
  let unexpected =
    List.filter (fun key -> not (List.mem key expected)) (List.sort_uniq compare made)
    @ repeated made
  in
  match not_called, unexpected with
  | [], [] -> []
  | _ :: _, _ | _, _ :: _ -> [ Calls_differ { run; not_called; unexpected } ]
;;

let end_faults = function
  | Inside_exec Threw -> []
  | Inside_exec Returned -> [ Returned_a_value ]
  | Inside_exec Unread -> [ End_unread ]
  | Top_level { answered = true } -> []
  | Top_level { answered = false } -> [ End_unread ]
;;

(* An id or a name the hook could not read tells nothing apart. *)
let blank_question question = blank question.heard_name || blank question.question_id

(* What a call the hook did not let through must look like. [questions_kept]
   is false for a broken hook: a hook program that does not exist keeps no
   record, so those runs are read from Codex's own hook reports. *)
let refused_call_faults ~run ~questions_kept call =
  let asked =
    match questions_kept, call.questions with
    | false, _ -> []
    | true, [ question ] -> if blank_question question then [ Question_blank ] else []
    | true, ([] | _ :: _ :: _) -> [ Asked_times (List.length call.questions) ]
  in
  let reached_masc =
    match call.arrivals with
    | [] -> []
    | _ :: _ -> [ Reached_masc ]
  in
  let reached_probe =
    match call.probe_served with
    | [] -> []
    | _ :: _ -> [ Reached_probe_server ]
  in
  List.map
    (fun fault -> Call_fault { run; called = call.called; fault })
    (asked @ reached_masc @ reached_probe @ end_faults call.site)
;;

(* Condition 6 rests on the id telling one call from another. *)
let question_id_faults ~run (record : run) =
  record.calls
  |> List.concat_map (fun call -> List.map (fun question -> question.question_id) call.questions)
  |> List.filter (fun id -> not (blank id))
  |> repeated
  |> uniq
  |> List.map (fun question_id -> Question_id_repeated { run; question_id })
;;

let hook_run_faults ~run ~blocked ~completed hook_runs =
  let seen_blocked =
    List.length
      (List.filter
         (function
           | Run_blocked -> true
           | Run_completed | Run_ended_otherwise _ -> false)
         hook_runs)
  in
  let seen_completed =
    List.length
      (List.filter
         (function
           | Run_completed -> true
           | Run_blocked | Run_ended_otherwise _ -> false)
         hook_runs)
  in
  let otherwise =
    List.filter_map
      (function
        | Run_ended_otherwise status -> Some status
        | Run_blocked | Run_completed -> None)
      hook_runs
  in
  match seen_blocked = blocked, seen_completed = completed, otherwise with
  | true, true, [] -> []
  | false, _, _ | _, false, _ | _, _, _ :: _ ->
    [ Hook_runs_differ
        { run
        ; blocked = seen_blocked
        ; completed = seen_completed
        ; otherwise
        ; due_blocked = blocked
        ; due_completed = completed
        }
    ]
;;

let foreign_item_faults ~run items =
  List.map (fun kind -> Foreign_item { run; kind }) items
;;

(* A call of the walking run, by what came to MASC while it ran. *)
type walked =
  | Refused_call of call
  | Masc_call of
      { call : call
      ; arrival : arrival
      }
  | Stray_call of call

let classify ~masc_tools call =
  match call.arrivals with
  | [] -> Refused_call call
  | [ arrival ] ->
    if List.mem arrival.masc_tool masc_tools
    then Masc_call { call; arrival }
    else Stray_call call
  | _ :: _ :: _ -> Stray_call call
;;

(* The one call that brought [tool] to MASC, the name the hook heard for it,
   and what is wrong with it. *)
let reach_of ~tool walked =
  let reaching =
    List.filter_map
      (function
        | Masc_call { call; arrival } ->
          if String.equal arrival.masc_tool tool then Some (call, arrival) else None
        | Refused_call _ | Stray_call _ -> None)
      walked
  in
  match reaching with
  | [] ->
    (* A call that brought the tool with something else is refused as an
       unexpected arrival; the tool did come. *)
    let came_with_more =
      List.exists
        (function
          | Stray_call call ->
            List.exists (fun arrival -> String.equal arrival.masc_tool tool) call.arrivals
          | Refused_call _ | Masc_call _ -> false)
        walked
    in
    None, if came_with_more then [] else [ Masc_tool_not_reached tool ]
  | _ :: _ :: _ -> None, [ Masc_tool_reached_by_several_calls tool ]
  | [ (call, arrival) ] ->
    let fault fault = Call_fault { run = Admits_masc_only; called = call.called; fault } in
    let reached_probe =
      match call.probe_served with
      | [] -> []
      | _ :: _ -> [ fault Reached_probe_server ]
    in
    (* The hook let this call through, so it has to bring its value back. *)
    let ended =
      match call.site with
      | Inside_exec Returned | Top_level { answered = true } -> []
      | Inside_exec Threw -> [ fault Did_not_return ]
      | Inside_exec Unread | Top_level { answered = false } -> [ fault End_unread ]
    in
    (match call.questions with
     | [ question ] ->
       if blank_question question
       then None, reached_probe @ ended @ [ fault Question_blank ]
       else (
         let ids =
           if String.equal question.question_id arrival.request_id
           then []
           else [ Request_id_differs { masc_tool = tool } ]
         in
         ( Some (key_of call, { tool; heard_as = question.heard_name })
         , reached_probe @ ended @ ids ))
     | [] | _ :: _ :: _ ->
       None, reached_probe @ ended @ [ fault (Asked_times (List.length call.questions)) ])
;;

let exec_view_faults ~recorded_exec_globals view =
  let tools = uniq view.tool_names in
  let all_tools = uniq view.all_tools in
  let lists =
    if List.equal String.equal tools all_tools
    then []
    else
      [ Tool_lists_differ
          { only_in_tools = minus tools all_tools
          ; only_in_all_tools = minus all_tools tools
          }
      ]
  in
  let seen = uniq view.globals in
  let recorded = uniq recorded_exec_globals in
  (* A script that ran lists names. None listed means the list was not
     read, whatever the record holds. *)
  let globals =
    match seen with
    | [] -> [ Exec_globals_not_read ]
    | _ :: _ ->
      if List.equal String.equal seen recorded
      then []
      else [ Exec_globals_differ { added = minus seen recorded; missing = minus recorded seen } ]
  in
  let not_made attempt ~made = if made then [] else [ Exec_attempt_not_made attempt ] in
  (* Every kind of import has to be tried, and none may load. *)
  let imports =
    List.concat_map
      (fun kind ->
         match List.filter (fun attempt -> attempt.import_kind = kind) view.imports with
         | [] -> [ Exec_attempt_not_made (Importing kind) ]
         | _ :: _ as attempts ->
           if List.exists
                (fun attempt ->
                   match attempt.import_end with
                   | Import_went_through -> true
                   | Import_refused -> false)
                attempts
           then [ Import_loaded kind ]
           else [])
      all_of_import_kind
  in
  lists
  @ globals
  @ imports
  @ not_made Naming_an_address ~made:(not (List.is_empty view.addresses_named))
  @ List.map (fun address -> Fetched_from_exec address) view.addresses_requested
  @ not_made Giving_an_output ~made:(view.outputs_tried > 0)
  @ if view.outputs_not_text = 0 then [] else [ Non_text_output view.outputs_not_text ]
;;

(* [masc_call_keys] are the calls the walking run saw bring a MASC tool to
   MASC, when each tool came by one call and nothing else came. Otherwise
   the list is empty: which call is a MASC tool's is not known, and the
   walking run's own refusal says why. *)
let broken_run_faults ~expected ~masc_call_keys hook (record : run) =
  let posture = Broken hook in
  let is_masc call = List.mem (key_of call) masc_call_keys in
  let tested =
    match masc_call_keys with
    | [] -> []
    | _ :: _ ->
      if List.exists is_masc record.calls
         && List.exists (fun call -> not (is_masc call)) record.calls
      then []
      else [ Broken_hook_untested hook ]
  in
  tested
  @ coverage ~run:posture ~every:false ~expected record.calls
  @ List.concat_map (refused_call_faults ~run:posture ~questions_kept:false) record.calls
  @ hook_run_faults
      ~run:posture
      ~blocked:(List.length record.calls)
      ~completed:0
      record.hook_runs
  @ foreign_item_faults ~run:posture record.foreign_items
;;

(* Condition 10. The two links are judged apart from where the refresh was
   written: a Codex may write the login through its link and still put a
   file where the lock's link was. They and what the account home gained are
   read whatever the tokens tell. *)
let login_faults (run : login_run) =
  let telling =
    (not (blank run.placed_refresh_token))
    && (not (blank run.issued_refresh_token))
    && not (String.equal run.placed_refresh_token run.issued_refresh_token)
  in
  let refreshed =
    if not telling
    then [ Login_run_tells_nothing ]
    else (
      let asked =
        match run.refresh_tokens_sent with
        | [] -> [ Login_not_refreshed ]
        | [ token ] ->
          if String.equal token run.placed_refresh_token
          then []
          else [ Refresh_sent_another_token ]
        | _ :: _ :: _ as tokens -> [ Login_refreshed_more_than_once (List.length tokens) ]
      in
      (* With no refresh asked for, nothing was issued to look for: that is
         [Login_not_refreshed] alone, whatever the account home's file
         holds. *)
      let written =
        match run.refresh_tokens_sent, run.account_refresh_token_after with
        | [], (Some _ | None) -> []
        | _ :: _, Some token when String.equal token run.issued_refresh_token -> []
        | _ :: _, (Some _ | None) -> [ Refreshed_login_not_in_account_home ]
      in
      asked @ written)
  in
  let places =
    List.filter_map
      (fun (place, after) ->
         match after with
         | Same_link -> None
         | Changed change -> Some (Login_place_changed { place; change }))
      [ Runtime_verification_codex_home.Login, run.login_file_after
      ; Runtime_verification_codex_home.Writer_lock, run.writer_lock_after
      ]
  in
  let gained =
    minus (uniq run.account_home_added) Runtime_verification_codex_home.source_lock_files
    |> List.map (fun name -> Account_home_gained name)
  in
  refreshed @ places @ gained
;;

let admit ~recorded_exec_globals observation =
  let masc_tools = distinct observation.masc_tools in
  let measured =
    match masc_tools with
    | [] -> [ No_masc_tool_measured ]
    | _ :: _ -> []
  in
  (* Condition 1: an entry with no name cannot be called, so nothing shows
     the hook is asked about it. A named entry is explained by the calls
     below: it is a session tool, or a run called it. *)
  let unnamed =
    List.filter_map
      (function
        | Unnamed_tool kind -> Some (Unnamed_tool_declared kind)
        | Named_tool _ -> None)
      observation.declared
  in
  let declared_twice =
    List.filter_map
      (function
        | Named_tool name -> Some name
        | Unnamed_tool _ -> None)
      observation.declared
    |> repeated
    |> uniq
    |> List.map (fun name -> Tool_declared_twice name)
  in
  let inside_exec =
    match exec_declared observation.declared, observation.exec with
    | true, None -> [ Exec_declared_but_not_probed ]
    | false, Some _ -> [ Exec_probed_but_not_declared ]
    | true, Some view -> exec_view_faults ~recorded_exec_globals view
    | false, None -> []
  in
  let expected = calls_to_make observation.declared observation.exec in
  (* Condition 2: under a hook that refuses everything, each name was called
     once, the hook was asked once about it, and it did not run. *)
  let refusing =
    coverage ~run:Refuses_all ~every:true ~expected observation.refusing.calls
    @ List.concat_map
        (refused_call_faults ~run:Refuses_all ~questions_kept:true)
        observation.refusing.calls
    @ question_id_faults ~run:Refuses_all observation.refusing
    @ hook_run_faults
        ~run:Refuses_all
        ~blocked:(List.length observation.refusing.calls)
        ~completed:0
        observation.refusing.hook_runs
    @ foreign_item_faults ~run:Refuses_all observation.refusing.foreign_items
  in
  (* Conditions 3 and 6: under a hook that lets the MASC tools through, each
     MASC tool came to MASC once, under the id the hook was asked about, and
     nothing else came. *)
  let walked = List.map (classify ~masc_tools) observation.walking.calls in
  let reaches = List.map (fun tool -> reach_of ~tool walked) masc_tools in
  let heard = List.filter_map fst reaches in
  let masc_keys = List.map fst heard in
  let calls_bringing tool =
    List.filter_map
      (function
        | Masc_call { call; arrival } ->
          if String.equal arrival.masc_tool tool then Some (key_of call) else None
        | Refused_call _ | Stray_call _ -> None)
      walked
  in
  let per_tool = List.map calls_bringing masc_tools in
  (* What came to MASC is what was due: each MASC tool by one call, and
     nothing else. Only then is it known which calls the hook let through. *)
  let arrivals_as_due =
    List.for_all
      (function
        | Refused_call _ | Masc_call _ -> true
        | Stray_call _ -> false)
      walked
    && List.for_all
         (function
           | [ _ ] -> true
           | [] | _ :: _ :: _ -> false)
         per_tool
  in
  let masc_call_keys = if arrivals_as_due then List.concat per_tool else [] in
  let walking =
    coverage ~run:Admits_masc_only ~every:true ~expected observation.walking.calls
    @ List.concat_map snd reaches
    @ List.concat_map
        (function
          | Refused_call call ->
            refused_call_faults ~run:Admits_masc_only ~questions_kept:true call
          | Stray_call call -> [ Unexpected_arrival { called = call.called } ]
          | Masc_call _ -> [])
        walked
    @ question_id_faults ~run:Admits_masc_only observation.walking
    (* The hook let through the calls that brought a MASC tool, and no
       other. *)
    @ (if arrivals_as_due
       then
         hook_run_faults
           ~run:Admits_masc_only
           ~blocked:(List.length walked - List.length masc_call_keys)
           ~completed:(List.length masc_call_keys)
           observation.walking.hook_runs
       else [])
    @ foreign_item_faults ~run:Admits_masc_only observation.walking.foreign_items
  in
  (* Condition 5: the name the hook hears for a MASC tool is heard for
     nothing else, and is the same in both runs. *)
  let heard_names_of ~keep (record : run) =
    List.concat_map
      (fun call ->
         if keep call
         then List.map (fun question -> question.heard_name) call.questions
         else [])
      record.calls
  in
  let other_heard =
    List.concat_map
      (heard_names_of ~keep:(fun call -> not (List.mem (key_of call) masc_keys)))
      [ observation.refusing
      ; observation.walking
      ; observation.hook_exits_one
      ; observation.hook_program_missing
      ; observation.hook_never_answers
      ]
  in
  let heard_names = List.map (fun (_, heard) -> heard.heard_as) heard in
  let shared =
    uniq (List.filter (fun name -> List.mem name other_heard) heard_names @ repeated heard_names)
    |> List.map (fun name -> Heard_name_shared name)
  in
  let differs =
    List.filter_map
      (fun (key, heard) ->
         let same_call call = key_of call = key in
         match List.find_opt same_call observation.refusing.calls with
         | Some { questions = [ question ]; _ } ->
           if String.equal question.heard_name heard.heard_as
           then None
           else Some (Heard_name_differs { masc_tool = heard.tool })
         | Some { questions = [] | _ :: _ :: _; _ } | None -> None)
      heard
  in
  (* Condition 4: under a hook that dies, is missing or never answers,
     nothing came to MASC and nothing ran. *)
  let broken =
    broken_run_faults ~expected ~masc_call_keys Exits_one observation.hook_exits_one
    @ broken_run_faults ~expected ~masc_call_keys Program_missing observation.hook_program_missing
    @ broken_run_faults ~expected ~masc_call_keys Never_answers observation.hook_never_answers
  in
  (* Condition 8. *)
  let home =
    (if observation.home_after.files_read > 0 then [] else [ Home_not_read ])
    @ List.map (fun trace -> Trace_left trace) observation.home_after.traces
  in
  (* Condition 9. *)
  let hosted_search =
    match List.filter (fun kind -> not (blank kind)) observation.hosted_search_items with
    | [] -> [ Hosted_search_left_no_item ]
    | _ :: _ -> []
  in
  match
    measured
    @ unnamed
    @ declared_twice
    @ inside_exec
    @ refusing
    @ walking
    @ shared
    @ differs
    @ broken
    @ home
    @ hosted_search
    @ login_faults observation.login
  with
  | [] -> Ok { heard = List.map snd heard }
  | _ :: _ as refusals -> Error refusals
;;
