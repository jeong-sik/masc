(* RFC a-secret-goes-only-where-its-reader-is, layer 2. A Keeper secret scope
   may name a value by its 1Password reference instead of holding it in a
   file. The server reads each reference at fixed times only (when it starts,
   and later when the operator asks) and keeps what it read in memory. A
   command never triggers a read: remote_ssh prepares one per Execute and
   Docker one per read, and a reference that failed would spend the service
   account's daily request budget once per command. *)

module One_password_ref = struct
  type t = string

  let scheme = "op://"

  (* 1Password's secret reference syntax: a part is letters, digits, '-',
     '_', '.' and spaces; any other name is written as the item's or field's
     ID, which is alphanumeric. https://www.1password.dev/cli/secret-reference-syntax *)
  let supported_char = function
    | 'a' .. 'z' | 'A' .. 'Z' | '0' .. '9' | '-' | '_' | '.' | ' ' -> true
    | _ -> false
  ;;

  let valid_part part = String.trim part <> "" && String.for_all supported_char part

  let valid_query query =
    String.split_on_char '&' query
    |> List.for_all (fun pair ->
      match String.split_on_char '=' pair with
      | [ key; value ] -> valid_part key && valid_part value
      | _ -> false)
  ;;

  (* The text is not quoted: an operator who pastes the secret itself where
     the reference belongs would otherwise see it in the start log. *)
  let parse text =
    let shape_error =
      "not a 1Password reference; write op://vault/item/field or \
       op://vault/item/section/field"
    in
    if not (String.starts_with ~prefix:scheme text)
    then Error shape_error
    else (
      let rest =
        String.sub text (String.length scheme) (String.length text - String.length scheme)
      in
      let path, query =
        match String.index_opt rest '?' with
        | None -> rest, None
        | Some i -> String.sub rest 0 i, Some (String.sub rest (i + 1) (String.length rest - i - 1))
      in
      let parts = String.split_on_char '/' path in
      let parts_ok =
        match parts with
        | [ _; _; _ ] | [ _; _; _; _ ] -> List.for_all valid_part parts
        | _ -> false
      in
      let query_ok = Option.fold ~none:true ~some:valid_query query in
      if parts_ok && query_ok then Ok text else Error shape_error)
  ;;

  let to_string t = t
  let equal = String.equal
end

let refs_file_name = "refs.toml"
let env_table = "env"

let parse_refs_table ~table ~file content =
  let entry (name, value) =
    match value with
    | Otoml.TomlString text ->
      (match One_password_ref.parse text with
       | Ok reference -> Ok (name, reference)
       | Error reason -> Error (Printf.sprintf "[%s] %s in %s is %s" table name file reason))
    | Otoml.TomlTable _ | Otoml.TomlInlineTable _ | Otoml.TomlArray _ | Otoml.TomlTableArray _
    | Otoml.TomlInteger _ | Otoml.TomlFloat _ | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
    | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ ->
      Error (Printf.sprintf "[%s] %s in %s must be a string" table name file)
  in
  let rec entries acc = function
    | [] -> Ok (List.rev acc)
    | item :: rest ->
      (match entry item with
       | Ok pair -> entries (pair :: acc) rest
       | Error _ as err -> err)
  in
  match Otoml_strings.parse content with
  | Error _ -> Error (Printf.sprintf "%s is not valid TOML" file)
  | Ok (Otoml.TomlTable top | Otoml.TomlInlineTable top) ->
    (match List.find_opt (fun (key, _) -> not (String.equal key table)) top with
     | Some (key, _) -> Error (Printf.sprintf "%s holds only the [%s] table, not %S" file table key)
     | None ->
       (match List.assoc_opt table top with
        | None -> Ok []
        | Some (Otoml.TomlTable items | Otoml.TomlInlineTable items) -> entries [] items
        | Some
            ( Otoml.TomlString _ | Otoml.TomlArray _ | Otoml.TomlTableArray _ | Otoml.TomlInteger _
            | Otoml.TomlFloat _ | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
            | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ ) ->
          Error (Printf.sprintf "[%s] in %s must be a table" table file)))
  | Ok
      ( Otoml.TomlString _ | Otoml.TomlArray _ | Otoml.TomlTableArray _ | Otoml.TomlInteger _
      | Otoml.TomlFloat _ | Otoml.TomlBoolean _ | Otoml.TomlOffsetDateTime _
      | Otoml.TomlLocalDateTime _ | Otoml.TomlLocalDate _ | Otoml.TomlLocalTime _ ) ->
    Error (Printf.sprintf "%s must be a TOML table" file)
;;

let parse_refs_file = parse_refs_table ~table:env_table ~file:refs_file_name

(* The scope root and the env name. *)
type key = string * string

type outcome =
  | Read of string
  | Failed of string

type entry =
  { reference : One_password_ref.t
  ; outcome : outcome
  }

type lookup =
  | Value of string
  | Not_read
  | Read_failed of string

(* Held only around table operations, which never suspend a fiber. The op
   process runs outside it. *)
let lock = Mutex.create ()
let table : (key, entry) Hashtbl.t = Hashtbl.create 16
let in_flight : (key, unit) Hashtbl.t = Hashtbl.create 16
let generation_counter = Atomic.make 0
let generation () = Atomic.get generation_counter

let lookup ~root ~name reference =
  Mutex.protect lock (fun () ->
    match Hashtbl.find_opt table (root, name) with
    | Some { reference = read; outcome } when One_password_ref.equal read reference ->
      (match outcome with
       | Read value -> Value value
       | Failed reason -> Read_failed reason)
    | Some _ | None -> Not_read)
;;

let values_under ~roots =
  Mutex.protect lock (fun () ->
    Hashtbl.fold
      (fun (root, _name) entry acc ->
         match entry.outcome with
         | Read value when List.exists (String.equal root) roots -> value :: acc
         | Read _ | Failed _ -> acc)
      table
      [])
;;

type reader = One_password_ref.t -> (string, string) result

let stderr_excerpt_bytes = 300

(* The refusal carries op's first stderr line, masked: shape patterns, and
   the token in case op ever echoes it. *)
let op_reason ~token text =
  let line =
    match String.index_opt text '\n' with
    | None -> text
    | Some i -> String.sub text 0 i
  in
  let line =
    Re.replace_string (Re.compile (Re.str token)) ~by:"***" (String.trim line)
    |> Secret_patterns.redact_text
  in
  if String.length line > stderr_excerpt_bytes then String.sub line 0 stderr_excerpt_bytes else line
;;

let run_op ~op ~token ~env ~timeout_sec reference =
  match
    Process_eio.run_argv_with_status_split_or_refusal
      ~timeout_sec
      ~env
      [ op; "read"; "--no-newline"; One_password_ref.to_string reference ]
  with
  | Error refusal -> Error (Process_eio.spawn_refusal_to_string refusal)
  | Ok (status, stdout, stderr) ->
    (match Process_eio.exit_reason_of_status status with
     | Process_eio.Completed 0 -> Ok stdout
     | Process_eio.Completed code ->
       Error (Printf.sprintf "op exited %d: %s" code (op_reason ~token stderr))
     | Process_eio.Timed_out -> Error (Printf.sprintf "op read ran past %gs" timeout_sec)
     | Process_eio.Signaled signal -> Error (Printf.sprintf "op was killed by signal %d" signal)
     | Process_eio.Stopped signal -> Error (Printf.sprintf "op was stopped by signal %d" signal))
;;

(* The token opens the whole vault, so it follows the rule of RFC
   a-secret-goes-only-where-its-reader-is for every place that holds a secret:
   outside the config root, and outside .masc/secrets, whose files are
   projected into Docker Keepers. *)
let token_file_place_error ~base_path ~secrets_dir token_file =
  let resolved = Exec_policy_paths.resolve_path token_file in
  let refused_dirs =
    [ Config_dir_resolver.config_root_path_for_base_path ~base_path; secrets_dir ]
  in
  List.find_map
    (fun dir ->
       if Exec_policy_paths.is_within_dir ~dir:(Exec_policy_paths.resolve_path dir) resolved
       then
         Some
           (Printf.sprintf
              "%s lies under %s, where no token may be kept; move the token file"
              Env_config_secret_refs.token_file_toml_key
              dir)
       else None)
    refused_dirs
;;

let read_token ~base_path ~secrets_dir token_file =
  match
    if Filename.is_relative token_file
    then Some (Printf.sprintf "%s must be an absolute path" Env_config_secret_refs.token_file_toml_key)
    else token_file_place_error ~base_path ~secrets_dir token_file
  with
  | Some reason -> Error reason
  | None ->
    (match
       Fs_compat.load_owned_regular_file_with_snapshot
         ~owner_uid:(Unix.getuid ())
         ~ownership_root:(Filename.dirname token_file)
         token_file
     with
     | Ok None -> Error (Printf.sprintf "%s names no file" Env_config_secret_refs.token_file_toml_key)
     | Ok (Some { Fs_compat.content; snapshot }) ->
       if snapshot.Fs_compat.permissions land 0o077 <> 0
       then
         Error
           (Printf.sprintf
              "%s may be read by other users; chmod 600 it"
              Env_config_secret_refs.token_file_toml_key)
       else (
         match Secret_text.strip_one_final_newline content |> String.trim with
         | "" ->
           Error (Printf.sprintf "%s holds an empty token" Env_config_secret_refs.token_file_toml_key)
         | token -> Ok token)
     | Error err ->
       Error
         (Printf.sprintf
            "%s: %s"
            Env_config_secret_refs.token_file_toml_key
            (Fs_compat.owned_regular_file_read_error_to_string err)))
;;

(* [op] gets the token and HOME, where it keeps its own config, and nothing
   else from the server's environment. *)
let op_reader ~base_path ~secrets_dir : (reader, string) result =
  match Env_config_secret_refs.op_path (), Env_config_secret_refs.token_file () with
  | None, _ -> Error (Printf.sprintf "%s is not set in runtime.toml" Env_config_secret_refs.op_toml_key)
  | Some _, None ->
    Error (Printf.sprintf "%s is not set in runtime.toml" Env_config_secret_refs.token_file_toml_key)
  | Some op, Some _ when Filename.is_relative op ->
    Error (Printf.sprintf "%s must be an absolute path" Env_config_secret_refs.op_toml_key)
  | Some op, Some token_file ->
    (match read_token ~base_path ~secrets_dir token_file with
     | Error _ as err -> err
     | Ok token ->
       let home =
         match Env_config_core.home_dir_opt () with
         | Some home -> [ "HOME=" ^ home ]
         | None -> []
       in
       let env = Array.of_list (("OP_SERVICE_ACCOUNT_TOKEN=" ^ token) :: home) in
       let timeout_sec = Env_config_secret_refs.read_timeout_sec () in
       Ok (run_op ~op ~token ~env ~timeout_sec))
;;

let claim key =
  Mutex.protect lock (fun () ->
    if Hashtbl.mem in_flight key
    then false
    else (
      Hashtbl.replace in_flight key ();
      true))
;;

let release key = Mutex.protect lock (fun () -> Hashtbl.remove in_flight key)

let store key entry =
  Mutex.protect lock (fun () ->
    Hashtbl.replace table key entry;
    Atomic.incr generation_counter)
;;

type read_summary =
  { read : int
  ; failed : int
  ; skipped_in_flight : int
  }

let empty_summary = { read = 0; failed = 0; skipped_in_flight = 0 }

let read_scope ~(reader : (reader, string) result) ~on_read ~root refs summary =
  List.fold_left
    (fun summary (name, reference) ->
       let key = root, name in
       if not (claim key)
       then { summary with skipped_in_flight = summary.skipped_in_flight + 1 }
       else
         Fun.protect
           ~finally:(fun () -> release key)
           (fun () ->
              let outcome =
                match reader with
                | Error reason -> Failed reason
                | Ok read ->
                  (match read reference with
                   | Ok value -> Read value
                   | Error reason -> Failed reason)
              in
              store key { reference; outcome };
              on_read ();
              match outcome with
              | Read _ -> { summary with read = summary.read + 1 }
              | Failed _ -> { summary with failed = summary.failed + 1 }))
    summary
    refs
;;

let read_scopes ~base_path ~secrets_dir ~on_read scopes =
  match List.filter (fun (_, refs) -> refs <> []) scopes with
  | [] -> empty_summary
  | scopes ->
    let reader = op_reader ~base_path ~secrets_dir in
    List.fold_left
      (fun summary (root, refs) -> read_scope ~reader ~on_read ~root refs summary)
      empty_summary
      scopes
;;
