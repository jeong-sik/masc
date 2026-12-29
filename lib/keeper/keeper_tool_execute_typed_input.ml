module Shell_gate = Masc_exec_command_gate.Shell_command_gate

type command = {
  shell : Masc_exec.Exec_program.t;
  text : string;
}

type process = {
  program : Masc_exec.Exec_program.t;
  arguments : string list;
}

type source =
  | Argv of process
  | Command of command

type intent = Auto | Request_effect

type execute_input = {
  intent : intent;
  source : source;
  timeout_sec : float option;
  background : bool;
  endpoint : string option;
  stdin_result : Agent_core_sha256.t option;
}

let argv_of_process { program; arguments } =
  Masc_exec.Exec_program.to_string program :: arguments
;;

(* What a call runs. A [Command] is a shell with the line as its command
   string, which is what [argv:["bash";"-c";S]] has always been, so the two
   fields produce the same child for the same text.

   The caller's argv stays whole. Rebuilding it as [shell; "-c"; script] from
   the recognised costume dropped every token that was not the shell, the [-c]
   or the script: the options before [-c] ([-n], [-e]), the positional
   arguments after the script, and the program's directory. [sh -n -c S] then
   ran S instead of only checking it, and a directory-qualified program lost
   its path (#39692). *)
let process_of_source = function
  | Argv process -> process
  | Command { shell; text } -> { program = shell; arguments = [ "-c"; text ] }
;;

(* JSON Schema type names, which split integers from other numbers — the
   typed-input errors below quote the schema's own vocabulary. The wire-level
   [Llm_provider.Json_util.json_type_name] merges both into "number"; this is
   deliberately not that function. *)
let json_schema_type_name (json : Yojson.Safe.t) =
  match json with
  | `Assoc _ -> "object"
  | `Bool _ -> "boolean"
  | `Float _ -> "number"
  | `Int _ -> "integer"
  | `Intlit _ -> "integer"
  | `List _ -> "array"
  | `Null -> "null"
  | `String _ -> "string"
;;

let result_errorf fmt = Printf.ksprintf (fun msg -> Error msg) fmt

let assoc_fields ~path (json : Yojson.Safe.t) =
  match json with
  | `Assoc fields -> Ok fields
  | value ->
    result_errorf
      "%s must be object, got %s"
      path
      (json_schema_type_name value)
;;

let member fields key = List.assoc_opt key fields

let reject_unknown_fields ~path ~allowed fields =
  let is_allowed key = List.exists (String.equal key) allowed in
  match List.find_opt (fun (key, _) -> not (is_allowed key)) fields with
  | None -> Ok ()
  | Some (key, _) ->
    result_errorf
      "%s.%s is not a supported typed Execute field; accepted: %s"
      path
      key
      (String.concat ", " allowed)
;;

let optional_string ~path fields key =
  match member fields key with
  | None | Some `Null -> Ok None
  | Some (`String value) -> Ok (Some value)
  | Some value ->
    result_errorf
      "%s.%s must be string, got %s"
      path
      key
      (json_schema_type_name value)
;;

let optional_bool ~path fields key =
  match member fields key with
  | None | Some `Null -> Ok None
  | Some (`Bool value) -> Ok (Some value)
  | Some value ->
    result_errorf
      "%s.%s must be boolean, got %s"
      path
      key
      (json_schema_type_name value)
;;

let optional_positive_float ~path fields key =
  let validate value =
    if Float.is_finite value && Float.compare value 0.0 > 0
    then Ok (Some value)
    else result_errorf "%s.%s must be finite and greater than zero" path key
  in
  match member fields key with
  | None | Some `Null -> Ok None
  | Some (`Float value) -> validate value
  | Some (`Int value) -> validate (Float.of_int value)
  | Some (`Intlit value) ->
    (match Float.of_string_opt value with
     | Some value -> validate value
     | None -> result_errorf "%s.%s must be a valid number" path key)
  | Some value ->
    result_errorf
      "%s.%s must be number, got %s"
      path
      key
      (json_schema_type_name value)
;;

let required_string_list ~path fields key =
  match member fields key with
  | Some (`List values) ->
    let rec loop index acc = function
      | [] -> Ok (List.rev acc)
      | `String value :: rest -> loop (index + 1) (value :: acc) rest
      | value :: _ ->
        result_errorf
          "%s.%s[%d] must be string, got %s"
          path
          key
          index
          (json_schema_type_name value)
    in
    loop 0 [] values
  | Some value ->
    result_errorf
      "%s.%s must be array, got %s"
      path
      key
      (json_schema_type_name value)
  | None -> result_errorf "%s.%s is required" path key
;;

(* An argument, a command text and a directory each reach the kernel as one
   C string, which ends at the first NUL. *)
let contains_nul text = String.contains text '\000'

(* [cd] is the shell's own directory, not a program. Spawned, it changes the
   directory of a child that exits immediately, so whatever the caller chained
   after it never runs. It also ignores the extra arguments and exits zero, so
   the call comes back successful with no output -- an empty answer that reads
   like a real one. Measured: 60 such calls, 56 of them reported successful and
   empty. Refusing it is not a judgement about argv content; there is no
   invocation of [cd] as a program that does anything. *)
let directory_change_program = "cd"

let process_of_argv argv =
  match argv with
  | [] ->
    Error
      "argv is empty — provide a non-empty process vector, e.g. \
       argv=[\"cat\",\"file.txt\"]"
  | name :: arguments ->
    (match
       ( Masc_exec.Exec_program.of_string name
       , List.find_mapi
           (fun index token -> if contains_nul token then Some (index, token) else None)
           argv )
     with
     | Error (`Unknown _), _ ->
       Error "argv[0] is empty — provide a non-empty program token"
     | Ok _, _ when String.equal (Filename.basename name) directory_change_program ->
       result_errorf
         "cd is the shell's own directory, not a program: %S would change the \
          directory of a child that exits immediately, and anything chained after \
          it would not run. Put the directory in the cwd field instead, and if you \
          meant to run one command after another put the whole line in the \
          command field."
         (String.concat " " argv)
     | Ok _, Some (index, token) ->
       result_errorf
         "argv[%d]=%S contains NUL; typed Execute argv strings cannot contain NUL \
          bytes"
         index
         token
     | Ok program, None -> Ok { program; arguments })
;;

(* POSIX, because a command that says nothing should get the shell every image
   has. A caller that needs bash says so. *)
module Defaults = Tool_defaults.Tool_execute

(* A closed list of bare names, the same one [Masc_exec.Shell_invocation] reads
   an argv's program by. The Gate classifies [command] as a script that a shell
   runs, so a string outside the list would run an arbitrary program on that
   text, and a name written with a directory an arbitrary file. *)
let shell_of_fields ~path fields =
  let open Result.Syntax in
  let* name = optional_string ~path fields Defaults.shell.key in
  (* DET-OK: an omitted shell is the schema's declared default ([shell] in
     config/tools/tool_execute.toml), not a guess. *)
  let name = Option.value name ~default:Defaults.shell.default in
  match Masc_exec.Exec_program.of_string name with
  | Ok shell when Masc_exec.Shell_invocation.is_shell_name name -> Ok shell
  | Ok _ | Error (`Unknown _) ->
    result_errorf
      "%s.shell is %S; a command runs under one of: %s"
      path
      name
      (String.concat ", " Masc_exec.Shell_invocation.shells)
;;

(* The schema's [oneOf] and this function are the same rule stated twice: a
   call names one form. Stating it here is what makes [source] a sum rather
   than two optional fields a validator has to reconcile. *)
let source_of_fields ~path fields =
  let open Result.Syntax in
  let named key =
    match member fields key with
    | None | Some `Null -> false
    | Some _ -> true
  in
  match named "command", named "argv" with
  | true, true ->
    result_errorf "%s names both command and argv; a call takes one form" path
  | true, false ->
    let* text = optional_string ~path fields "command" in
    (* [named "command"] is what put us in this arm, so the field is present;
       a default here would turn "not a string" into an empty command. *)
    (match text with
     | None -> result_errorf "%s.command must be a string" path
     | Some text when String.trim text = "" -> result_errorf "%s.command is empty" path
     | Some text when contains_nul text ->
       Error
         "command contains NUL; typed Execute command text cannot contain NUL bytes"
     | Some text ->
       let* shell = shell_of_fields ~path fields in
       Ok (Command { shell; text }))
  | false, true ->
    let* argv = required_string_list ~path fields "argv" in
    let* process = process_of_argv argv in
    Ok (Argv process)
  | false, false -> result_errorf "%s.argv or %s.command is required" path path
;;

(* A name the registry is asked for as written. A blank one names nothing, and
   reading it as "the Keeper's own endpoint" would run the command somewhere
   the caller did not say. *)
let endpoint_of_fields ~path fields =
  let open Result.Syntax in
  let* endpoint = optional_string ~path fields "endpoint" in
  match Option.map String.trim endpoint with
  | None -> Ok None
  | Some "" -> result_errorf "%s.endpoint must name an endpoint; omit it to run on the Keeper's own" path
  | Some name -> Ok (Some name)
;;

(* Read before anything else is known about the call, so each answers only what
   it is asked. A call that is not an object names no endpoint and no
   directory; [of_json] refuses that call later, where the refusal can say
   where it would have run. *)
let fields_or_none (json : Yojson.Safe.t) =
  match json with
  | `Assoc fields -> fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> []
;;

let requested_endpoint json = endpoint_of_fields ~path:"$" (fields_or_none json)

let requested_cwd json =
  let open Result.Syntax in
  let* cwd = optional_string ~path:"$" (fields_or_none json) "cwd" in
  match cwd with
  | Some cwd when contains_nul cwd ->
    Error "cwd contains NUL; typed Execute cwd cannot contain NUL bytes"
  | Some _ | None -> Ok cwd
;;

(* Only the form of the id is read here. Whether the store holds it is the
   dispatcher's question, as an [endpoint]'s name is. *)
let stdin_result_of_fields ~path fields =
  let open Result.Syntax in
  let* text = optional_string ~path fields "stdin_result" in
  match text with
  | None -> Ok None
  | Some text ->
    (match Agent_core_sha256.of_hex text with
     | Ok sha256 -> Ok (Some sha256)
     | Error invalid ->
       result_errorf
         "%s.stdin_result must be the sha256 of a stored result: %s"
         path
         (Agent_core_sha256.hex_error_to_string invalid))
;;

let of_json (json : Yojson.Safe.t) =
  let open Result.Syntax in
  let* fields = assoc_fields ~path:"$" json in
  (* [cwd] is admitted here and read by [requested_cwd]. *)
  let* () =
    reject_unknown_fields
      ~path:"$"
      ~allowed:
        [ "argv"
        ; "command"
        ; "shell"
        ; "cwd"
        ; "timeout_sec"
        ; "intent"
        ; "run_in_background"
        ; "endpoint"
        ; "stdin_result"
        ]
      fields
  in
  let* intent =
    match Option.value (member fields Defaults.intent.key) ~default:(`String Defaults.intent.default) with
    | `String "auto" -> Ok Auto
    | `String "request_effect" -> Ok Request_effect
    | _ -> Error "$.intent must be auto or request_effect"
  in
  let* timeout_sec = optional_positive_float ~path:"$" fields "timeout_sec" in
  let* background = optional_bool ~path:"$" fields Defaults.run_in_background.key in
  (* DET-OK: an omitted run_in_background is the schema's declared default
     ([run_in_background] in config/tools/tool_execute.toml), not a guess. *)
  let background = Option.value background ~default:Defaults.run_in_background.default in
  let* endpoint = endpoint_of_fields ~path:"$" fields in
  let* stdin_result = stdin_result_of_fields ~path:"$" fields in
  let* source = source_of_fields ~path:"$" fields in
  Ok { source; timeout_sec; intent; background; endpoint; stdin_result }
;;

let requests_background json =
  match of_json json with
  | Ok { background; _ } -> background
  | Error _ -> false
;;

let reads_stored_result json =
  match of_json json with
  | Ok { stdin_result; _ } -> Option.is_some stdin_result
  | Error _ -> false
;;

(* [argv:["sh";"-c";S]] reaches the gate as one opaque program with two literal
   arguments, so whatever S contains is counted as nothing at all. This
   recognises a call that is a script in an argv costume and says what the gate
   would have made of the script. A [Command] is read the same way, as the
   process it runs.

   Recognition and classification only: nothing here changes what runs. *)
let hidden_script_findings ~sandbox { source; _ } =
  let gate_sandbox = { Shell_gate.target = sandbox } in
  let syntax_policy =
    { Shell_gate.redirect_allowed = true; allow_pipes = true }
  in
  match Keeper_tooling.Shell_costume.of_argv (argv_of_process (process_of_source source)) with
  | None -> []
  | Some costume ->
    [ ( costume.Keeper_tooling.Shell_costume.shell
      , Keeper_tooling.Shell_costume.classify ~syntax_policy ~sandbox:gate_sandbox costume )
    ]
;;

let to_shell_ir ~sandbox ~cwd { source; _ } =
  let { program; arguments } = process_of_source source in
  Keeper_tooling.Execute_shell_ir.simple_bin ~cwd_raw:cwd ~sandbox program arguments
;;
