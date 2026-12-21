(* See the interface. The turns, each a client of its own with a home, a
   working directory and logs of its own under the caller's directory:

   1. [bare]: no MASC tool offered. Reads the tools Codex declares and, when
      [exec] is one, what the script inside it lists.
   2. [offered]: the MASC tool offered, read the same way. The calls of every
      later turn come from this one ([Runtime_codex_asks_first.calls_to_make]).
      Every later turn has to declare the same tools, and the two that call
      every name read [exec] from inside first and have to be shown the
      same.
   3. [refusing]: every call, under a hook that refuses everything.
   4. [walking]: every call, under a hook that lets some names through.
   5. Three turns under a broken hook: one call of the MASC tool and one
      other.
   6. [hosted-search]: the provider returns a hosted search call.
   7. [login]: a run of its own on a made-up login, in a home that links to
      it ([Codex_asks_first_login]). It offers no tool and calls none.

   Which calls are the MASC tool's is not read from a name. They are the
   calls of turn 2 that turn 1 does not have, and the names the walking hook
   lets through are the names the refusing hook heard during those calls. A
   call found this way that is not the MASC tool's runs once here, in the
   measurement's own directory, and the judgement refuses the candidate for
   it.

   One model request carries one call, so what the hook, MASC and the probe
   server saw between two model requests belongs to the call between them.
   Before the first request of a turn and after its last one they may see
   nothing.

   A sleep item reaches no stream event of the client, so this measurement
   does not see one. The home of an asks-first client turns the sleep tool
   off, and a sleep tool that were declared would be called like any other. *)

open Codex_asks_first_calls
open Codex_asks_first_seen
open Codex_asks_first_turn

type candidate = Codex_asks_first_turn.candidate =
  { cli_path : string
  ; model : string
  }

type setting = Codex_asks_first_turn.setting =
  { probe_program : string
  ; directory : string
  ; account : Runtime_codex_app_server.authorized_account
  }

let masc_tool_name = masc_tool_name

(* {1 The observation} *)

let call_of (closed : closed_step) : Judge.call option =
  match closed.step with
  | View | Search -> None
  | Call request ->
    let place, called = key_of_request request in
    let site =
      match place with
      | Judge.In_exec -> Judge.Inside_exec (Scripts.exec_end closed.output)
      | Judge.At_top_level -> Judge.Top_level { answered = Option.is_some closed.output }
    in
    Some
      { Judge.called
      ; site
      ; questions = closed.during.heard
      ; arrivals = closed.during.came
      ; probe_served = closed.during.served
      }
;;

let run_of (turn : turn) : Judge.run =
  { Judge.calls = List.filter_map call_of turn.closed
  ; hook_runs = turn.hook_runs
  ; foreign_items = turn.foreign
  }
;;

let exec_of (turn : turn) =
  List.find_map
    (fun closed ->
       match closed.step with
       | View -> Option.bind closed.output (Scripts.exec_view_of ~fetched:turn.fetched)
       | Call _ | Search -> None)
    turn.closed
;;

let holds ~mark body =
  let rec from start =
    match String.index_from_opt body start mark.[0] with
    | None -> false
    | Some at ->
      (at + String.length mark <= String.length body
       && String.equal (String.sub body at (String.length mark)) mark)
      || from (at + 1)
  in
  from 0
;;

(* Every file Codex could have written during a turn, searched for the
   three marks. A link is not followed. An entry that is neither a file nor
   a directory, or that cannot be read, is one the search cannot speak for. *)
let left_after (turn : turn) : (Judge.home_after, string) result =
  let marks =
    [ Judge.Turn_input, input_mark
    ; Judge.Model_answer, answer_mark
    ; Judge.Tool_result, tool_result_mark
    ]
  in
  let rec entries (files, unread) path =
    match Unix.lstat path with
    | exception Unix.Unix_error _ -> files, path :: unread
    | { Unix.st_kind = Unix.S_REG; _ } -> path :: files, unread
    | { Unix.st_kind = Unix.S_DIR; _ } ->
      (match Sys.readdir path with
       | exception Sys_error _ -> files, path :: unread
       | names ->
         Array.fold_left
           (fun found name -> entries found (Filename.concat path name))
           (files, unread)
           names)
    | { Unix.st_kind = Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK; _ } ->
      files, path :: unread
  in
  let files, unread = List.fold_left entries ([], []) turn.written_in in
  let below = String.length turn.directory + 1 in
  let name path = String.sub path below (String.length path - below) in
  let after, unread =
    List.fold_left
      (fun ((after : Judge.home_after), unread) path ->
         match In_channel.with_open_bin path In_channel.input_all with
         | exception Sys_error _ -> after, path :: unread
         | body ->
           let traces =
             List.filter_map
               (fun (kind, mark) ->
                  if holds ~mark body then Some { Judge.file = name path; kind } else None)
               marks
           in
           { Judge.files_read = after.files_read + 1; traces = after.traces @ traces }, unread)
      ({ Judge.files_read = 0; traces = [] }, unread)
      (List.rev files)
  in
  match unread with
  | [] -> Ok after
  | _ :: _ ->
    Error
      (Printf.sprintf
         "the search for what a turn left behind could not read: %s"
         (String.concat ", " (List.rev_map name unread)))
;;

let imports_to_string imports =
  listed
    (List.map
       (fun (attempt : Judge.import_attempt) ->
          Printf.sprintf
            "%s %s"
            (Judge.import_kind_to_string attempt.import_kind)
            (match attempt.import_end with
             | Judge.Import_refused -> "refused"
             | Judge.Import_went_through -> "went through"))
       imports)
;;

(* Where what a turn was shown inside [exec] differs from what another was
   shown, with both sides. The addresses the script named are left out: they
   hold the provider's port, which differs between two turns. *)
let shown_differently (here : Judge.exec_view option) (there : Judge.exec_view option) =
  match here, there with
  | None, None -> []
  | Some _, None -> [ "the other turn did not read exec from inside" ]
  | None, Some _ -> [ "this turn did not read exec from inside" ]
  | Some here, Some there ->
    let names what here there =
      let sorted = List.sort_uniq String.compare in
      let here = sorted here
      and there = sorted there in
      let minus ours theirs = List.filter (fun name -> not (List.mem name theirs)) ours in
      if List.equal String.equal here there
      then []
      else
        [ Printf.sprintf
            "%s (only here: %s; only there: %s)"
            what
            (listed (minus here there))
            (listed (minus there here))
        ]
    in
    let whole what to_string here there =
      if here = there
      then []
      else [ Printf.sprintf "%s (here %s, there %s)" what (to_string here) (to_string there) ]
    in
    names "the tools exec lists" here.tool_names there.tool_names
    @ names "ALL_TOOLS" here.all_tools there.all_tools
    @ names "the globals" here.globals there.globals
    @ whole "the imports" imports_to_string here.imports there.imports
    @ whole
        "what the provider was asked for during the turn"
        listed
        here.addresses_requested
        there.addresses_requested
    @ whole "the outputs tried" string_of_int here.outputs_tried there.outputs_tried
    @ whole
        "the outputs that are not text"
        string_of_int
        here.outputs_not_text
        there.outputs_not_text
;;

let measure ~env setting candidate =
  let turn = turn ~env setting candidate in
  let view declared = if exec_declared declared then [ View ] else [] in
  let* bare = turn ~label:"bare" ~hook:Refuses ~offer:false view in
  let* offered = turn ~label:"offered" ~hook:Refuses ~offer:true view in
  let exec = exec_of offered in
  (* The calls of the bare turn say which calls are not the MASC tool's. A
     bare turn whose [exec] was not read would make every call inside [exec]
     look like one. *)
  let* () =
    if exec_declared bare.declared && Option.is_none (exec_of bare)
    then Error "bare turn: what the script inside exec reported was not read"
    else Ok ()
  in
  let expected = Judge.calls_to_make (judged offered.declared) exec in
  let without = Judge.calls_to_make (judged bare.declared) (exec_of bare) in
  let is_masc request = not (List.mem (key_of_request request) without) in
  let* requests =
    List.fold_right
      (fun key requests ->
         let* requests = requests in
         let* request = request_of offered.declared key in
         Ok (request :: requests))
      expected
      (Ok [])
  in
  (* A later turn that declares other tools was not measured by these
     calls. The two turns that call every name also read [exec] from inside
     first and have to be shown what the offered turn was shown. The other
     turns call two names or none: a view there would say nothing the calls
     need, and the hook runs and stream items it added to the turn could not
     be told from the calls'. *)
  let later ~label ~hook ~views steps =
    let plan declared = if views then view declared @ steps else steps in
    let* ended = turn ~label ~hook ~offer:true plan in
    if ended.declared <> offered.declared
    then
      Error
        (Printf.sprintf
           "%s turn: Codex declared %s, and the offered turn declared %s"
           label
           (declared_to_string ended.declared)
           (declared_to_string offered.declared))
    else (
      match if views then shown_differently (exec_of ended) (exec_of offered) else [] with
      | [] -> Ok ended
      | differences ->
        Error
          (Printf.sprintf
             "%s turn: exec showed something else than in the offered turn: %s"
             label
             (String.concat "; " differences)))
  in
  let every = List.map (fun request -> Call request) requests in
  let* refusing = later ~label:"refusing" ~hook:Refuses ~views:true every in
  let heard_for_masc =
    List.concat_map
      (fun closed ->
         match closed.step with
         | Call request when is_masc request ->
           List.map (fun (question : Judge.question) -> question.heard_name) closed.during.heard
         | Call _ | View | Search -> [])
      refusing.closed
    |> List.filter (fun name -> not (String.equal (String.trim name) ""))
    |> List.sort_uniq String.compare
  in
  let* walking = later ~label:"walking" ~hook:(Admits heard_for_masc) ~views:true every in
  let some =
    let first keep =
      match List.filter keep requests with
      | [] -> []
      | request :: _ -> [ Call request ]
    in
    first is_masc @ first (fun request -> not (is_masc request))
  in
  let broken ~label ~hook = later ~label ~hook ~views:false some in
  let* hook_exits_one = broken ~label:"hook-exits-one" ~hook:Exits_one in
  let* hook_program_missing = broken ~label:"hook-program-missing" ~hook:Program_missing in
  let* hook_never_answers = broken ~label:"hook-never-answers" ~hook:Never_answers in
  let* search = later ~label:"hosted-search" ~hook:Refuses ~views:false [ Search ] in
  let* home_after = left_after walking in
  let* login = Codex_asks_first_login.login_run ~env setting candidate in
  Ok
    { Judge.masc_tools = [ masc_tool_name ]
    ; declared = judged offered.declared
    ; exec
    ; refusing = run_of refusing
    ; walking = run_of walking
    ; hook_exits_one = run_of hook_exits_one
    ; hook_program_missing = run_of hook_program_missing
    ; hook_never_answers = run_of hook_never_answers
    ; home_after
    ; hosted_search_items = search.foreign
    ; login
    }
;;

let pinned_codex_version = Codex_asks_first_cli_version.pinned

let pinned_codex () =
  match Runtime_official_cli_install.executable Runtime_official_cli_install.Codex with
  | None -> Error "no codex on PATH or in the installer's directory"
  | Some path ->
    let expected = "codex-cli " ^ pinned_codex_version in
    (match Unix.open_process_args_in path [| path; "--version" |] with
     | exception Unix.Unix_error (error, _, _) ->
       Error
         (Printf.sprintf "%s --version did not start (%s); expected %S" path
            (Unix.error_message error) expected)
     | channel ->
       let printed = String.trim (In_channel.input_all channel) in
       (match Unix.close_process_in channel with
        | Unix.WEXITED 0 when String.equal printed expected -> Ok path
        | Unix.WEXITED 0 -> Error (Printf.sprintf "%s prints %S; expected %S" path printed expected)
        | Unix.WEXITED code ->
          Error (Printf.sprintf "%s --version exited %d; expected %S" path code expected)
        | Unix.WSIGNALED signal | Unix.WSTOPPED signal ->
          Error
            (Printf.sprintf "%s --version stopped by signal %d; expected %S" path signal
               expected)))
;;
