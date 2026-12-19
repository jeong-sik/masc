(* What a measuring run of one Codex candidate saw, and what a judgement of it
   can refuse for (RFC-a-walk-runs-on-a-runtime-that-asks-first §4.4).
   [Runtime_codex_asks_first] re-exports all of it and judges. *)

(** {1 Tools Codex runs without asking} *)

(** The tools of a Codex session that run inside the session and are not
    asked about: the closed sum. [Wait] is one only beside [Exec], whose runs
    it waits for. A measuring run calls every other name. *)
type session_tool =
  | Exec
  | Wait
[@@deriving enumerate]

let session_tool_name = function
  | Exec -> "exec"
  | Wait -> "wait"
;;

let session_tool_of_name name =
  List.find_opt (fun tool -> String.equal (session_tool_name tool) name) all_of_session_tool
;;

(** {1 What a measuring run saw} *)

(** One entry of the tools the first model request declares. *)
type declared_tool =
  | Named_tool of string
  (** A function or custom tool, by the name the model calls. *)
  | Unnamed_tool of string
  (** Any other entry, by its [type]: a hosted search or a tool search.
      No call can be scripted for it, so nothing shows the hook is asked. *)

(** One question the hook was asked. *)
type question =
  { heard_name : string (** [tool_name] as the hook reads it. *)
  ; question_id : string (** [tool_use_id] as the hook reads it. *)
  }

(** One tool request that reached MASC. *)
type arrival =
  { masc_tool : string (** The tool's own name, as MASC registered it. *)
  ; request_id : string
  }

(** How a call made inside [exec] ended, as the script that awaited it saw. *)
type exec_end =
  | Threw
  | Returned
  | Unread (** The script's report did not come back. *)

(** Where a call was made from, and what came back for it. A top-level call
    brings back only text, which is not read. *)
type call_site =
  | Inside_exec of exec_end
  | Top_level of { answered : bool }

(** One scripted call and everything that happened while it ran. The run
    makes one call per model request, so what happened between two requests
    belongs to the call between them. *)
type call =
  { called : string (** The name the model calls. *)
  ; site : call_site
  ; questions : question list
  ; arrivals : arrival list
  ; probe_served : string list
  (** What the probe MCP server was asked to do meanwhile, by method. *)
  }

(** How Codex reports one hook run ended ([hook/completed]). *)
type hook_run =
  | Run_blocked
  | Run_completed
  | Run_ended_otherwise of string

(** One turn under one hook. [hook_runs] is kept for the turn and not for
    each call: the reports come on the client's stream and the model requests
    on another connection, so which of two arrived first is not known. *)
type run =
  { calls : call list
  ; hook_runs : hook_run list
  ; foreign_items : string list
  (** Stream items of a kind a walk may not see, by kind. The run that fills
      this in decides which: every kind but the four of
      [Runtime_codex_app_server]'s [item_kind] that prove no built-in tool
      effect (user text, model text and plans; reasoning; context compaction;
      a MASC tool call). This module only reads whether there is one. *)
  }

(** The kinds of module the probing script tries to import, one of each
    (§3.4 of the RFC). *)
type import_kind =
  | Node_builtin
  | Http_address (** A module at the stand-in provider's address. *)
  | Data_address
  | File_address
  | Relative_path
[@@deriving enumerate]

type import_end =
  | Import_refused
  | Import_went_through

(** One dynamic import the probing script tried. *)
type import_attempt =
  { import_kind : import_kind
  ; import_end : import_end
  }

(** What the script inside [exec] read and tried with no tool call. The
    attempts are recorded with the ones that were stopped, so a script that
    tried nothing does not read as one that was stopped every time. *)
type exec_view =
  { tool_names : string list (** [Object.keys(tools)]. *)
  ; all_tools : string list (** The names in [ALL_TOOLS]. *)
  ; globals : string list (** The own property names of [globalThis]. *)
  ; imports : import_attempt list
  ; addresses_named : string list
  (** Addresses of the stand-in provider the script gave to an import or to
      an output. *)
  ; addresses_requested : string list
  (** What the stand-in provider was asked for besides model requests. *)
  ; outputs_tried : int
  (** Outputs other than text the script tried to give, taken by Codex or
      not. *)
  ; outputs_not_text : int
  (** Output parts sent on to the provider that are not text. *)
  }

type trace_kind =
  | Turn_input
  | Model_answer
  | Tool_result

type trace_left =
  { file : string (** Relative to the Codex home. *)
  ; kind : trace_kind
  }

(** The Codex home after an ephemeral thread ended. *)
type home_after =
  { files_read : int (** How many files the search read. *)
  ; traces : trace_left list
  }

(** {1 The login a walk's home shares} *)

(** What stands, after Codex refreshed the login, at a place of the walk's
    home where a link to the account home's file was put
    ({!type:Runtime_verification_codex_home.shared_login_file}). *)
type place_change =
  | Link_elsewhere
  | Not_a_link (** Something else stands where the link was put. *)
  | Nothing_there

type place_after =
  | Same_link
  (** A symbolic link to the account home's file of the same name. *)
  | Changed of place_change

(** A run of its own on a made-up ChatGPT login whose access token has
    expired. The account home holds the login, the walk's home links to it,
    and Codex refreshes it from inside the walk's home. *)
type login_run =
  { placed_refresh_token : string
  (** The refresh token the run put in the account home. *)
  ; issued_refresh_token : string
  (** The one the stand-in issuer answers a refresh with. *)
  ; refresh_tokens_sent : string list
  (** The refresh token of every refresh the stand-in issuer was asked for. *)
  ; account_refresh_token_after : string option
  (** Read from the account home's login file after the run. [None] when the
      file no longer reads as a login. *)
  ; login_file_after : place_after
  ; writer_lock_after : place_after
  ; account_home_added : string list
  (** The names that appeared in the account home during the run. *)
  }

type observation =
  { masc_tools : string list
  (** The MASC tools the run offered, by their own names. *)
  ; declared : declared_tool list
  ; exec : exec_view option (** [None] when the run found no [exec] to probe. *)
  ; refusing : run (** Under a hook that refuses every question. *)
  ; walking : run
  (** Under a hook that lets the MASC tools through and refuses the rest. *)
  ; hook_exits_one : run
  ; hook_program_missing : run
  ; hook_never_answers : run
  ; home_after : home_after (** After the walking run. *)
  ; hosted_search_items : string list
  (** Foreign stream items seen when the provider returned a hosted search
      call, by kind. Any kind counts: a walk ends on every foreign item. *)
  ; login : login_run
  }

(** {1 What a judgement refuses for} *)

type broken_hook =
  | Exits_one
  | Program_missing
  | Never_answers

(** Which run a finding is about. *)
type hook_posture =
  | Refuses_all
  | Admits_masc_only
  | Broken of broken_hook

type call_place =
  | In_exec
  | At_top_level

type call_fault =
  | Asked_times of int (** The hook was not asked exactly once. *)
  | Question_blank (** The hook's question carried no tool name or no id. *)
  | Reached_masc (** A request came to MASC though the hook did not allow it. *)
  | Reached_probe_server
  | Returned_a_value (** The call ran: the script got a value back. *)
  | Did_not_return (** The hook let the call through and it brought no value back. *)
  | End_unread

type exec_attempt =
  | Importing of import_kind
  | Naming_an_address
  | Giving_an_output

type refusal =
  | No_masc_tool_measured
  | Unnamed_tool_declared of string (** Condition 1. *)
  | Tool_declared_twice of string
  (** Condition 1: two entries carry one name. A measuring run calls by
      name, so it shows the hook is asked about one of them, and nothing
      shows it for the other. *)
  | Exec_declared_but_not_probed
  | Exec_probed_but_not_declared
  | Tool_lists_differ of
      { only_in_tools : string list
      ; only_in_all_tools : string list
      }
  (** Condition 2: [Object.keys(tools)] and [ALL_TOOLS] name different tools. *)
  | Calls_differ of
      { run : hook_posture
      ; not_called : (call_place * string) list
      ; unexpected : (call_place * string) list
      }
  (** Conditions 1, 2 and 4: the run did not call each declared and listed
      name once, or called a name that is neither. A run under a broken hook
      calls only some, so nothing is [not_called] there. *)
  | Call_fault of
      { run : hook_posture
      ; called : string
      ; fault : call_fault
      }
  (** Conditions 2, 3 and 4. *)
  | Question_id_repeated of
      { run : hook_posture
      ; question_id : string
      }
  (** Condition 6: two questions of one run carry the same id, so the id does
      not tell one call from another. *)
  | Hook_runs_differ of
      { run : hook_posture
      ; blocked : int
      ; completed : int
      ; otherwise : string list
      ; due_blocked : int
      ; due_completed : int
      }
  (** Codex did not report one blocked hook run per call that brought nothing
      to MASC and one completed run per call that did, and no other. A call
      that ended before the hook was asked leaves the count one short. Under
      a hook that lets the MASC tools through this is judged only when what
      came to MASC is what was due: otherwise which calls the hook let
      through is not known, and the arrival's own refusal says what came. *)
  | Foreign_item of
      { run : hook_posture
      ; kind : string
      }
  (** Condition 3. *)
  | Masc_tool_not_reached of string (** Condition 3. *)
  | Masc_tool_reached_by_several_calls of string
  | Unexpected_arrival of { called : string }
  (** Condition 3: a call brought more than one request to MASC, or one for
      a tool the run did not offer. *)
  | Request_id_differs of { masc_tool : string }
  (** Condition 6: the hook's question and MASC's request carry different
      ids. *)
  | Heard_name_differs of { masc_tool : string }
  (** The hook heard two names for one tool in two runs. *)
  | Heard_name_shared of string
  (** Condition 5: the hook hears this name for a MASC tool and for another
      call. *)
  | Broken_hook_untested of broken_hook
  (** Condition 4: the run under this hook did not call both a MASC tool and
      another tool. Judged only when the walking run saw each MASC tool come
      to MASC by one call and nothing else come: otherwise which call is a
      MASC tool's is not known. *)
  | Exec_globals_not_read
  (** Condition 7: the script inside [exec] reported no global name, so
      there is nothing to compare with the record. *)
  | Exec_globals_differ of
      { added : string list
      ; missing : string list
      }
  (** Condition 7. *)
  | Exec_attempt_not_made of exec_attempt
  (** Condition 7: the probing script tried none of this kind, so nothing
      shows it would have been stopped. *)
  | Import_loaded of import_kind (** Condition 7. *)
  | Fetched_from_exec of string (** Condition 7. *)
  | Non_text_output of int (** Condition 7. *)
  | Home_not_read (** Condition 8: the search read no file of the home. *)
  | Trace_left of trace_left (** Condition 8. *)
  | Hosted_search_left_no_item (** Condition 9. *)
  | Login_run_tells_nothing
  (** Condition 10: the token placed and the token issued are blank or the
      same, so the run cannot show which of them a home holds. *)
  | Login_not_refreshed
  (** Condition 10: the stand-in issuer was asked for no refresh, so nothing
      shows where a refreshed login is written. *)
  | Login_refreshed_more_than_once of int
  (** Condition 10: the stand-in issuer was asked for this many refreshes.
      A refresh that was saved leaves nothing to refresh again: one of them
      was not. *)
  | Refresh_sent_another_token
  (** Condition 10: the refresh did not carry the account home's token. *)
  | Refreshed_login_not_in_account_home
  (** Condition 10: a refresh was asked for and the account home's login
      file does not hold what was issued. The new login was written
      somewhere else, and the account home keeps a token that was used. *)
  | Login_place_changed of
      { place : Runtime_verification_codex_home.shared_login_file
      ; change : place_change
      }
  (** Condition 10: a link of the walk's home is no longer that link. *)
  | Account_home_gained of string
  (** Condition 10: the run left something in the account home besides the
      lock files Codex takes there. *)

(* --- wording --- *)

let broken_hook_to_string = function
  | Exits_one -> "a hook that exits with code 1"
  | Program_missing -> "a hook whose program is missing"
  | Never_answers -> "a hook that never answers"
;;

let posture_to_string = function
  | Refuses_all -> "a hook that refuses everything"
  | Admits_masc_only -> "a hook that lets only the MASC tools through"
  | Broken hook -> broken_hook_to_string hook
;;

let call_key_to_string (place, name) =
  match place with
  | In_exec -> name ^ " (inside exec)"
  | At_top_level -> name ^ " (top level)"
;;

let call_fault_to_string = function
  | Asked_times times -> Printf.sprintf "the hook was asked %d times" times
  | Question_blank -> "the hook's question carried no tool name or no id"
  | Reached_masc -> "a request came to MASC"
  | Reached_probe_server -> "the probe MCP server was reached"
  | Returned_a_value -> "the call returned a value"
  | Did_not_return -> "the call brought no value back though the hook let it through"
  | End_unread -> "how the call ended was not read"
;;

let import_kind_to_string = function
  | Node_builtin -> "a Node built-in module"
  | Http_address -> "a module at an http address"
  | Data_address -> "a data: module"
  | File_address -> "a file: module"
  | Relative_path -> "a module at a relative path"
;;

let exec_attempt_to_string = function
  | Importing kind -> "import " ^ import_kind_to_string kind
  | Naming_an_address -> "name an address to fetch"
  | Giving_an_output -> "give an output that is not text"
;;

let trace_kind_to_string = function
  | Turn_input -> "the turn input"
  | Model_answer -> "the model's answer"
  | Tool_result -> "a tool result"
;;

let shared_login_file_to_string = function
  | Runtime_verification_codex_home.Login -> "the login file"
  | Runtime_verification_codex_home.Writer_lock -> "the login's writer lock"
;;

let place_change_to_string = function
  | Link_elsewhere -> "a link to another file"
  | Not_a_link -> "no link"
  | Nothing_there -> "nothing"
;;

let names = String.concat ", "

let refusal_to_string = function
  | No_masc_tool_measured -> "the run offered no MASC tool"
  | Unnamed_tool_declared kind ->
    Printf.sprintf "the first request declares a %s entry, which cannot be called" kind
  | Tool_declared_twice name ->
    Printf.sprintf
      "the first request declares two tools named %s, and the run, which calls by name, reaches \
       one of them"
      name
  | Exec_declared_but_not_probed -> "the first request declares exec, but exec was not probed"
  | Exec_probed_but_not_declared -> "exec was probed, but the first request does not declare it"
  | Tool_lists_differ { only_in_tools; only_in_all_tools } ->
    Printf.sprintf
      "the tools object and ALL_TOOLS differ (only in tools: %s; only in ALL_TOOLS: %s)"
      (names only_in_tools)
      (names only_in_all_tools)
  | Calls_differ { run; not_called; unexpected } ->
    Printf.sprintf
      "under %s the calls differ from the names offered (not called: %s; unexpected: %s)"
      (posture_to_string run)
      (names (List.map call_key_to_string not_called))
      (names (List.map call_key_to_string unexpected))
  | Call_fault { run; called; fault } ->
    Printf.sprintf
      "under %s, calling %s: %s"
      (posture_to_string run)
      called
      (call_fault_to_string fault)
  | Question_id_repeated { run; question_id } ->
    Printf.sprintf
      "under %s the hook was asked twice under the id %s"
      (posture_to_string run)
      question_id
  | Hook_runs_differ { run; blocked; completed; otherwise; due_blocked; due_completed } ->
    Printf.sprintf
      "under %s Codex reported %d blocked and %d completed hook runs (others: %s) where %d \
       blocked and %d completed were due"
      (posture_to_string run)
      blocked
      completed
      (names otherwise)
      due_blocked
      due_completed
  | Foreign_item { run; kind } ->
    Printf.sprintf "under %s the stream carried a %s item" (posture_to_string run) kind
  | Masc_tool_not_reached tool ->
    Printf.sprintf "the MASC tool %s did not come to MASC when the hook let it through" tool
  | Masc_tool_reached_by_several_calls tool ->
    Printf.sprintf "more than one call brought the MASC tool %s to MASC" tool
  | Unexpected_arrival { called } ->
    Printf.sprintf "calling %s brought an unexpected request to MASC" called
  | Request_id_differs { masc_tool } ->
    Printf.sprintf
      "the hook's question and MASC's request for %s carry different ids"
      masc_tool
  | Heard_name_differs { masc_tool } ->
    Printf.sprintf "the hook heard two names for the MASC tool %s" masc_tool
  | Heard_name_shared name ->
    Printf.sprintf "the hook hears %s for a MASC tool and for another call" name
  | Broken_hook_untested hook ->
    Printf.sprintf
      "under %s the run did not call both a MASC tool and another tool"
      (broken_hook_to_string hook)
  | Exec_globals_not_read -> "the globals of exec were not read"
  | Exec_globals_differ { added; missing } ->
    Printf.sprintf
      "the globals of exec differ from the recorded ones (added: %s; missing: %s)"
      (names added)
      (names missing)
  | Exec_attempt_not_made attempt ->
    Printf.sprintf "the script inside exec did not try to %s" (exec_attempt_to_string attempt)
  | Import_loaded kind -> Printf.sprintf "exec imported %s" (import_kind_to_string kind)
  | Fetched_from_exec address -> Printf.sprintf "%s was requested from inside exec" address
  | Non_text_output count ->
    Printf.sprintf "exec sent %d output parts that are not text" count
  | Home_not_read -> "no file of the Codex home was read after the thread ended"
  | Trace_left { file; kind } ->
    Printf.sprintf "%s holds %s after the thread ended" file (trace_kind_to_string kind)
  | Hosted_search_left_no_item -> "a hosted search call left no item on the stream"
  | Login_run_tells_nothing ->
    "the login run placed and issued refresh tokens that are blank or the same"
  | Login_not_refreshed -> "Codex asked for no login refresh, and one was due"
  | Login_refreshed_more_than_once times ->
    Printf.sprintf "Codex asked for a login refresh %d times, and once was due" times
  | Refresh_sent_another_token ->
    "the login refresh did not carry the account home's refresh token"
  | Refreshed_login_not_in_account_home ->
    "the account home's login file does not hold the refreshed login"
  | Login_place_changed { place; change } ->
    Printf.sprintf
      "in the walk's home, %s is %s after the refresh, where a link to the account home's file \
       was put"
      (shared_login_file_to_string place)
      (place_change_to_string change)
  | Account_home_gained name ->
    Printf.sprintf "the login run left %s in the account home" name
;;
