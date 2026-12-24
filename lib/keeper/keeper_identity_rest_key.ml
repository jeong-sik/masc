(** See keeper_identity_rest_key.mli. *)

module Profile = Keeper_types_profile
module Projection = Keeper_secret_projection

(* How a Keeper's runtime hands its secret env to the commands it runs. *)
type receipt =
  | Every_name
      (** docker: the container starts with every entry in an env file
          ({!Keeper_secret_projection.docker_args_for_keeper}). *)
  | Named of Exec_ssh_endpoint.t
      (** remote_ssh: the endpoint's shim admits a request's env by its
          [env_allowlist] ({!Keeper_sandbox_ssh.secret_env_for_keeper}). *)
  | No_name
      (** micro_vm: no caller env crosses into a guest. *)
  | Unknown of string
      (** The Keeper's declaration or its endpoint does not read, so which
          names its commands receive cannot be told. *)

(* Read from the Keeper's own declaration, as the turn reads it: the turn's
   [sandbox_profile] is that declaration's and nothing else. A remote_ssh
   Keeper's endpoint is resolved the way its commands resolve it. *)
let commands_receive ~base_path ~keeper_name =
  match Profile.load_keeper_profile_defaults_result_for_base_path ~base_path keeper_name with
  | Error error -> Unknown (Profile.keeper_toml_load_error_to_string error)
  | Ok defaults ->
    (match defaults.Profile.sandbox_profile with
     | Some Keeper_types_profile_sandbox.Docker -> Every_name
     | Some Keeper_types_profile_sandbox.Micro_vm -> No_name
     | Some Keeper_types_profile_sandbox.Remote_ssh ->
       (match Keeper_sandbox_ssh.resolve_endpoint ~base_path ~keeper_name with
        | Ok endpoint -> Named endpoint
        | Error detail -> Unknown detail)
     | None -> Unknown "its declaration names no sandbox_profile")

(* Why no remote_ssh Keeper's commands receive an entry under a name,
   whatever the endpoint's allowlist says. *)
type reserved =
  | Github_login of string
      (** Each Keeper acts as its own GitHub login, so a GitHub token in the
          secret env never reaches its commands. *)
  | Wire_refused of string
      (** The remote wire refuses the name: the shim drops it. *)

let reserved name =
  if List.mem name Exec_ssh_protocol.github_token_env_names then Some (Github_login name)
  else if Exec_ssh_protocol.denylisted_env_name name then Some (Wire_refused name)
  else None

(* The shell path drops both for a remote_ssh Keeper. A docker Keeper's env
   file carries every entry, so there the shell does not. The read drops
   them on every runtime: the same declaration is read the same way whoever
   the Keeper is, and the answer does not depend on the runtime. *)
let refused_as_reserved = function
  | Github_login name ->
    Printf.sprintf
      "%s is a GitHub token name. Each Keeper acts as its own GitHub login, so a remote_ssh \
       Keeper's commands never receive an entry under it, and this read uses no such name on \
       any runtime. Declare another token_env."
      name
  | Wire_refused name ->
    Printf.sprintf
      "%s is a name the remote wire refuses, so a remote_ssh Keeper's commands never receive an \
       entry under it, and this read uses no such name on any runtime. Declare another token_env."
      name

(* Whether the shared entry is read: only when the commands of this Keeper's
   runtime receive it. The Keeper's own entry is not asked that, and is read
   first and on every runtime, because the entry is the Keeper's own. *)
let shared_received ~base_path ~keeper_name ~token_env =
  match commands_receive ~base_path ~keeper_name with
  | Every_name -> Ok ()
  | Named endpoint ->
    (match Keeper_sandbox_ssh.admitted_secret_name ~endpoint token_env with
     | true -> Ok ()
     | false -> Error ())
  | No_name | Unknown _ -> Error ()

(* What to do when the commands of this Keeper's runtime do not receive the
   entry: set it in the Keeper's own secrets, which are read on every
   runtime. On a remote_ssh Keeper a shared entry has a second way, through
   the endpoint's allowlist. The words say only that. Whether the shared
   store holds the entry, and whether the allowlist lists its name, is not
   this Keeper's to learn from a refusal, so the words are the same whether
   the store holds it or not. *)
let not_received ~base_path ~keeper_name ~token_env =
  let second_way =
    match commands_receive ~base_path ~keeper_name with
    | Named _ ->
      " On a remote_ssh Keeper a shared entry reaches the commands only when the \
       endpoint's env_allowlist lists the name."
    | Every_name | No_name | Unknown _ -> ""
  in
  Printf.sprintf "This Keeper's commands do not receive %s, so set `%s` in this Keeper's own secrets.%s"
    token_env token_env second_way

(* The value of an entry the read may use, when a header can carry it. *)
let usable ~token_env value =
  if String.trim value = "" then
    Error (Printf.sprintf "%s is set in this Keeper's secrets but is empty: put the key there." token_env)
  else if String.exists (fun c -> Char.Ascii.is_control c) value then
    (* The secret store refuses a value with CR, LF or NUL and admits any
       other control character. A header line cannot carry one, so the key
       is refused here, before anything is sent. *)
    Error
      (Printf.sprintf
         "%s holds a control character, which cannot travel in an HTTP header. Put the key in \
          this Keeper's secrets without one."
         token_env)
  else Ok value

let read ~base_path ~keeper_name ~token_env =
  let entry scope =
    Projection.env_entry_in_scope ~base_path ~keeper_name ~scope token_env
    |> Result.map_error (fun detail ->
      Printf.sprintf "This Keeper's secrets cannot be read, so %s cannot be read: %s" token_env detail)
  in
  let not_received () = Error (not_received ~base_path ~keeper_name ~token_env) in
  match reserved token_env with
  | Some reserved -> Error (refused_as_reserved reserved)
  | None ->
    (match entry Projection.Keeper_secret with
     | Error _ as error -> error
     | Ok (Some value) -> usable ~token_env value
     | Ok None ->
       (* The shared store is opened only for a Keeper whose commands receive
          the name. For any other, an error of that store would say what it
          holds. *)
       (match shared_received ~base_path ~keeper_name ~token_env with
        | Error () -> not_received ()
        | Ok () ->
          (match entry Projection.Shared_secret with
           | Error _ as error -> error
           | Ok (Some value) -> usable ~token_env value
           | Ok None -> not_received ())))
;;
