module Shell_gate = Masc_exec_command_gate.Shell_command_gate

type command = {
  shell : string;
  text : string;
}

(* POSIX, because a command that says nothing should get the shell every image
   has. A caller that needs bash says so, and a normalised costume says what
   its argv said. *)
let default_command_shell = "sh"

type source =
  | Argv of string list
  | Command of command

type intent = Auto | Request_effect

type execute_input = {
  intent : intent;
  source : source;
  cwd : string option;
  timeout_sec : float option;
  background : bool;
  endpoint : string option;
  stdin_result : string option;
}

type validation_error =
  | Empty_argv
  | Empty_program
  | Directory_change_is_not_a_program of { requested : string }
  | Argv_contains_nul of {
      index : int;
      token : string;
    }
  | Command_contains_nul
  | Cwd_contains_nul
  | Cwd_not_absolute of string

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
    let* command = optional_string ~path fields "command" in
    (* [named "command"] is what put us in this arm, so the field is present;
       a default here would turn "not a string" into an empty command. *)
    (match command with
     | None -> result_errorf "%s.command must be a string" path
     | Some command ->
       if String.trim command = ""
       then result_errorf "%s.command is empty" path
       else
         let* shell = optional_string ~path fields "shell" in
         (* DET-OK: an omitted shell is the schema's declared default
            ([shell] in config/tools/tool_execute.toml), not a guess. *)
         let shell = Option.value shell ~default:default_command_shell in
         (* A closed list of bare names, the same one
            [Masc_exec.Shell_invocation] reads an argv's program by. The Gate
            classifies [command] as the script and does not look at this
            field, so a string outside the list would run an arbitrary
            program on that text, and a name written with a directory an
            arbitrary file. *)
         if not (Masc_exec.Shell_invocation.is_shell_name shell)
         then
           result_errorf
             "%s.shell is %S; a command runs under one of: %s"
             path
             shell
             (String.concat ", " Masc_exec.Shell_invocation.shells)
         else Ok (Command { shell; text = command }))
  | false, true ->
    let* argv = required_string_list ~path fields "argv" in
    Ok (Argv argv)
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

(* Read before anything else is known about the call, so it answers only what
   it is asked. A call that is not an object named no endpoint; [of_json]
   refuses that call later, where the refusal can say where it would have
   run. *)
let requested_endpoint (json : Yojson.Safe.t) =
  match json with
  | `Assoc fields -> endpoint_of_fields ~path:"$" fields
  | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ -> Ok None
;;

(* Only the form of the id is read here. Whether the store holds it is the
   dispatcher's question, as an [endpoint]'s name is. *)
let stdin_result_of_fields ~path fields =
  let open Result.Syntax in
  let* sha256 = optional_string ~path fields "stdin_result" in
  match sha256 with
  | None -> Ok None
  | Some sha256 ->
    (match Tool_output.validate_sha256 sha256 with
     | Ok () -> Ok (Some sha256)
     | Error invalid ->
       result_errorf
         "%s.stdin_result must be the sha256 of a stored result: %s"
         path
         (Tool_output.invalid_sha256_to_string invalid))
;;

let of_json (json : Yojson.Safe.t) =
  let open Result.Syntax in
  let* fields = assoc_fields ~path:"$" json in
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
  let* intent = match member fields "intent" with
    | None | Some (`String "auto") -> Ok Auto
    | Some (`String "request_effect") -> Ok Request_effect
    | _ -> Error "$.intent must be auto or request_effect"
  in
  let* cwd = optional_string ~path:"$" fields "cwd" in
  let* timeout_sec = optional_positive_float ~path:"$" fields "timeout_sec" in
  let* background = optional_bool ~path:"$" fields "run_in_background" in
  (* DET-OK: an omitted run_in_background is the schema's declared default
     ([run_in_background] in config/tools/tool_execute.toml), not a guess. *)
  let background = Option.value background ~default:false in
  let* endpoint = endpoint_of_fields ~path:"$" fields in
  let* stdin_result = stdin_result_of_fields ~path:"$" fields in
  let* source = source_of_fields ~path:"$" fields in
  Ok { source; cwd; timeout_sec; intent; background; endpoint; stdin_result }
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

let check_argv argv =
  let rec loop i = function
    | [] -> Ok ()
    | token :: _ when String.contains token '\000' ->
      Error (Argv_contains_nul { index = i; token })
    | _ :: rest -> loop (i + 1) rest
  in
  loop 0 argv
;;

(* The directory reaches the kernel as a path, so a NUL in it is cut short
   the same way one in an argument is. *)
let check_cwd = function
  | None -> Ok ()
  | Some path when String.contains path '\000' -> Error Cwd_contains_nul
  | Some path when String.length path > 0 && path.[0] = '/' -> Ok ()
  | Some path -> Error (Cwd_not_absolute path)
;;

(* [cd] is the shell's own directory, not a program. Spawned, it changes the
   directory of a child that exits immediately, so whatever the caller chained
   after it never runs. It also ignores the extra arguments and exits zero, so
   the call comes back successful with no output -- an empty answer that reads
   like a real one. Measured: 60 such calls, 56 of them reported successful and
   empty. Refusing it is not a judgement about argv content; there is no
   invocation of [cd] as a program that does anything. *)
let directory_change_program = "cd"

let check_exec ~argv ~cwd =
  let open Result.Syntax in
  match argv with
  | [] -> Error Empty_argv
  | program :: _ when String.equal program "" -> Error Empty_program
  | program :: _ when String.equal (Filename.basename program) directory_change_program ->
    Error (Directory_change_is_not_a_program { requested = String.concat " " argv })
  | _ ->
    let* () = check_argv argv in
    check_cwd cwd
;;

let validate
      { source; cwd; timeout_sec = _; intent = _; background = _; endpoint = _; stdin_result = _ }
  =
  let open Result.Syntax in
  let* () = check_cwd cwd in
  match source with
  | Command { text; _ } ->
      (* The shell receives the text as one argument of its own, so it crosses
         the same process boundary an argv token does. *)
      if String.contains text '\000' then Error Command_contains_nul else Ok ()
  | Argv argv -> check_exec ~argv ~cwd:None
;;

let shell_bin = function
  | [] -> Error Empty_argv
  | program :: argv ->
    (match Masc_exec.Exec_program.of_string program with
     | Ok bin -> Ok (bin, argv)
     | Error (`Unknown _) -> Error Empty_program)
;;

let shell_simple ?(sandbox = Masc_exec.Sandbox_target.host ()) ?cwd argv =
  let open Result.Syntax in
  let* bin, arguments = shell_bin argv in
  Ok
    (Keeper_tooling.Execute_shell_ir.simple_bin
       ?cwd_raw:cwd
       ~sandbox
       bin
       arguments)
;;

(* Through the gate, not around it. [Bash.parse_string] ownership sits inside
   the command-gate library on purpose -- its own interface says so, and a
   ratchet counts the caller files -- so the shell form crosses the same
   boundary a shell frontend would. [gate_raw] has carried this entrypoint,
   with tests, and had no production caller until now. *)
(* [argv:["sh";"-c";S]] reaches the gate as one opaque program with two literal
   arguments, so whatever S contains is counted as nothing at all.  This walks
   the staged form, recognises the ones that are a script in an argv costume,
   and says what the gate would have made of each.

   Recognition and classification only: nothing here changes what runs.

   The [Command] source is walked too, as [shell; "-c"; text]. It used to
   yield nothing on the grounds that it "already crossed the gate", which was
   true while crossing the gate decided whether it ran. It no longer does. A
   command that says [<<EOF] gets no advice any more: the stdin field is gone
   from the schema and the shell runs the heredoc as written, so the finding
   is recognition and classification only. *)
let hidden_script_findings ~sandbox { source; _ } =
  let gate_sandbox = { Shell_gate.target = sandbox } in
  let syntax_policy =
    { Shell_gate.redirect_allowed = true; allow_pipes = true }
  in
  let of_costume costume =
    ( costume.Keeper_tooling.Shell_costume.shell
    , Keeper_tooling.Shell_costume.classify ~syntax_policy ~sandbox:gate_sandbox costume )
  in
  match source with
  | Command { shell; text } ->
    (* Through [of_argv], not around it: the classifier's idea of a shell form
       is the one the normalisation in [to_shell_ir_unvalidated] uses, and two
       of them would drift. *)
    (match Keeper_tooling.Shell_costume.of_argv [ shell; "-c"; text ] with
     | None -> []
     | Some costume -> [ of_costume costume ])
  | Argv argv ->
    Option.to_list (Option.map of_costume (Keeper_tooling.Shell_costume.of_argv argv))
;;

(* The command goes to a real shell on
   the far side of the keeper's boundary, which is what [argv:["bash";"-c";S]]
   has always reached. [shell_simple] builds the same [Simple] that form
   builds, so the two fields produce the same child for the same text. *)
let command_to_shell ~sandbox ~cwd { shell; text } =
  shell_simple ~sandbox ?cwd [ shell; "-c"; text ]
;;

let to_shell_ir_unvalidated
      ?(sandbox = Masc_exec.Sandbox_target.host ())
      { source; cwd; timeout_sec = _; intent = _; background = _; endpoint = _; stdin_result = _ }
  =
  (* An argv whose program is a
     shell with [-c] is a command line wearing an argv costume: it takes the
     same shell path the [command] field does, so there is no second way to
     reach one. Nothing is classified here any more. Whether the subset can
     represent the text decided which of two execution models it got, and that
     decision is now the field's, so the classifier speaks as a judge
     (telemetry, [escaped_shell] advice) rather than as a router.

     The caller's argv goes to [shell_simple] whole. Rebuilding it as
     [shell; "-c"; script] from the recognised costume dropped every token
     that was not the shell, the [-c] or the script: the options before [-c]
     ([-n], [-e]), the positional arguments after the script, and the
     program's directory. [sh -n -c S] then ran S instead of only checking it,
     and a directory-qualified program lost its path (#39692). *)
  match source with
  | Command command -> command_to_shell ~sandbox ~cwd command
  | Argv argv -> shell_simple ~sandbox ?cwd argv
;;

let to_shell_ir ?sandbox input =
  let open Result.Syntax in
  let* () = validate input in
  to_shell_ir_unvalidated ?sandbox input
;;

let pp_validation_error ppf = function
  | Directory_change_is_not_a_program { requested } ->
    Format.fprintf
      ppf
      "cd is the shell's own directory, not a program: %S would change the \
       directory of a child that exits immediately, and anything chained after \
       it would not run. Put the directory in the cwd field instead, and if you \
       meant to run one command after another put the whole line in the \
       command field."
      requested
  | Empty_argv ->
    Format.pp_print_string ppf
      "argv is empty — provide a non-empty process vector, \
       e.g. argv=[\"cat\",\"file.txt\"]"
  | Empty_program ->
    Format.pp_print_string ppf
      "argv[0] is empty — provide a non-empty program token"
  | Argv_contains_nul { index; token } ->
    Format.fprintf
      ppf
      "argv[%d]=%S contains NUL; typed Execute argv strings \
       cannot contain NUL bytes"
      index
      token
  | Command_contains_nul ->
      Format.pp_print_string ppf
        "command contains NUL; typed Execute command text \
         cannot contain NUL bytes"
  | Cwd_contains_nul ->
      Format.pp_print_string ppf
        "cwd contains NUL; typed Execute cwd cannot contain NUL bytes"
  | Cwd_not_absolute path ->
    Format.fprintf ppf "cwd %S is not absolute" path
;;
