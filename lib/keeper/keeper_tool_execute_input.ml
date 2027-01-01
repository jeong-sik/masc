(* Typed Execute input projections.

   Static helpers around [Keeper_tool_execute_typed_input] - quote a token for
   policy strings, and render its [Argv] or [Command] back to a shell-command
   string (for policy validation + auditing).

   Extracted from [Keeper_tool_execute_runtime] (godfile decomp). Pure mapping
   over typed input + Stdlib. *)

let assoc_upsert key value = function
  | `Assoc fields ->
    `Assoc ((key, value) :: List.filter (fun (k, _) -> not (String.equal k key)) fields)
  | other -> other
;;

let git_grep_process query = [ "python3"; "-I"; "-c"; Keeper_git_grep_source.program; query ]
let git_grep_argv query = git_grep_process (Yojson.Safe.to_string query)

let shell_quote_for_policy token =
  let safe_char = function
    | 'A' .. 'Z' | 'a' .. 'z' | '0' .. '9' | '_' | '-' | '.' | '/' | ':' | '=' | ',' ->
      true
    | _ -> false
  in
  if String.length token > 0 && String.for_all safe_char token
  then token
  else (
    let parts = String.split_on_char '\'' token in
    "'" ^ String.concat "'\\''" parts ^ "'")
;;

let typed_stage_command_text argv =
  argv |> List.map shell_quote_for_policy |> String.concat " "
;;

let typed_input_command_text
      ({ source; _ } : Keeper_tool_execute_typed_input.execute_input)
  =
  match source with
  (* The command is already the line this wants to render. The shell that
     runs it is not part of the line the caller wrote. *)
  | Keeper_tool_execute_typed_input.Command { text; shell = _ } -> text
  | Keeper_tool_execute_typed_input.Argv process ->
    typed_stage_command_text (Keeper_tool_execute_typed_input.argv_of_process process)
;;

(* The first line of the embedded program is identical for all searches.
   Show its query only for the exact executable, flags and program approved.
   Policy, audit and execution continue to use the entire command. *)
let typed_input_call_summary (input : Keeper_tool_execute_typed_input.execute_input) =
  let first_line () = String_util.first_nonblank_line (typed_input_command_text input) in
  let line =
    match input.source with
    | Command _ -> first_line ()
    | Argv process ->
      let argv = Keeper_tool_execute_typed_input.argv_of_process process in
      (match List.rev argv with
       | query :: _
         when List.equal String.equal argv (git_grep_process query)
              && not (String.contains query '\n' || String.contains query '\r') ->
         Some ("git_grep (누락된 파일은 origin에서 받음) " ^ query)
       | _ -> first_line ())
  in
  match input.stdin_result with
  | None -> line
  | Some sha256 ->
    Option.map
      (fun line ->
        Printf.sprintf "%s < stored result %s" line (Agent_core_sha256.to_hex sha256))
      line
;;

(* Execute's callable surface is synchronous: the call holds the Keeper's only
   turn slot until the process ends, so a caller that names no budget is asking
   the Keeper to wait for however long the command happens to take. Nothing
   below this decides otherwise — an absent [timeout_sec] used to mean
   unbounded.

   Measured over 2026-08-20..24 on the reference workspace: 9,396 of 10,331
   Execute calls named no budget, and those held 76% of all Execute wall clock.
   The longest single untimed call ran 29 minutes.

   600s is inside the range callers who do name a budget already use (10s to
   900s), and it is above every legitimate run in that window except one
   [dune test] at 1,077s. A whole test suite is the call that should state its
   own budget, and being stopped is how its author finds that out. *)
let default_timeout_sec = 600.

(* Who set the budget, kept beside the number. A run stopped at a limit its
   caller never chose reads as exit 124, which [Process_eio] documents as
   indistinguishable from a program that exits 124 on its own — so the result
   has to be able to say which limit stopped it. *)
type timeout_budget =
  | Named_by_caller of float
  | Default of float

let timeout_budget_seconds = function
  | Named_by_caller seconds | Default seconds -> seconds
;;

let typed_input_timeout_budget
      ({ timeout_sec; _ } : Keeper_tool_execute_typed_input.execute_input)
  =
  match timeout_sec with
  | Some seconds -> Named_by_caller seconds
  | None -> Default default_timeout_sec
;;

let typed_input_timeout_sec input =
  timeout_budget_seconds (typed_input_timeout_budget input)
;;
