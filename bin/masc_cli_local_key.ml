(* See the interface. *)

module Local = Authz_local_operator
module Owner = Masc_cli_owner_upgrade
module Remote = Masc_cli_runtime_config_remote

open Result.Syntax

let ended_of_body body =
  match Yojson.Safe.from_string body with
  | json -> Json_decode_fields.required_int_field json "ended"
  | exception Yojson.Json_error detail -> Error detail
;;

(* [confirmed] asks the kernel for the server of the workspace. It is asked
   before each request, so a process that took the port meanwhile gets neither
   the new key nor the new session. *)
let end_earlier_sign_ins ~clock ~confirmed ~base_path =
  let* origin = confirmed () in
  let* cookie = Owner.refresh_local_operator_session ~clock ~origin ~base_path in
  let* origin = confirmed () in
  let* status, answer =
    Masc_http_client.post_sync
      ~clock
      ~timeout_sec:Masc_http_client.default_request_timeout_sec
      ~url:(origin ^ Login_session_routes.end_others_path)
      ~headers:(Owner.session_headers ~origin cookie)
      ~body:"{}"
      ()
  in
  if status = 200
  then
    ended_of_body answer
    |> Result.map_error (fun detail ->
      "the server ended them and its answer was not understood: " ^ detail)
  else Error (Remote.refusal ~action:"to end the earlier sign-ins" ~status answer)
;;

(* The key goes first. While the old one works, whoever holds it makes another
   sign-in for each one that is ended. *)
let replace ~clock ~confirmed ~base_path =
  let* (_ : string) =
    Result.map_error (fun reason -> reason ^ " The key was not changed.") (confirmed ())
  in
  let not_ended key_path reason =
    Printf.sprintf
      "%s holds a new key, and the sign-ins made with the old one may still work: %s\n\
       Run the command again to end them."
      key_path
      reason
  in
  let* key_path =
    Local.write_key ~base_path (Local.draw_key ())
    |> Result.map_error (fun error ->
      let reason = Local.write_error_to_string error in
      match error with
      | Local.Replaced_but_not_durable { path; detail = (_ : string) } -> not_ended path reason
      | Local.Directory_unusable _ | Local.Not_replaced _ -> reason)
  in
  match end_earlier_sign_ins ~clock ~confirmed ~base_path with
  | Ok ended -> Ok (key_path, ended)
  | Error reason -> Error (not_ended key_path reason)
;;

let ended_line = function
  | 0 -> "The local operator was signed in nowhere else."
  | 1 -> "One earlier sign-in of the local operator is ended."
  | ended -> Printf.sprintf "%d earlier sign-ins of the local operator are ended." ended
;;

(** Writes a new [<base_path>/.masc/auth/local-operator.key], signs this
    computer in with it, and ends every other sign-in of the local operator. The
    running server of [base_path] does the last two, so without one the command
    refuses and writes nothing.

    The old key signs nobody in once the new one is written: the server reads
    the file at each sign-in, and a link of [masc dashboard] ends with the key
    that it was asked with. A failure after that says that the key is new and
    the earlier sign-ins may still work, and returns [1]; running the command
    again begins with another key. The PATs of the local operator stay, and the
    command says how to end them. *)
let rotate ~base_path ~port =
  let confirmed () = Owner.confirmed_origin ~base_path ~port in
  match
    Owner.with_http (fun (_ : Eio.Switch.t) clock -> replace ~clock ~confirmed ~base_path)
  with
  | Error reason ->
    Printf.eprintf "masc auth rotate-local-key: %s\n%!" reason;
    1
  | Ok (key_path, ended) ->
    List.iter
      print_endline
      [ "The local key is new: " ^ key_path
      ; "This computer is signed in with it: " ^ Local.session_path ~base_path
      ; ended_line ended
      ; "Its access tokens (PATs) still work. If the old key leaked, look through them with \
         masc auth pat list, and end one with masc auth pat revoke PAT_ID."
      ];
    0
;;

open Cmdliner

let cmd =
  let doc =
    "Replace the key that signs the host-local operator in, and end every other \
     sign-in of that operator."
  in
  let man =
    [ `S Manpage.s_description
    ; `P
        "For a key that leaked, and for one whose file is gone. The server of \
         the workspace must be running. The command writes a new \
         .masc/auth/local-operator.key, signs this computer in with it, and \
         ends every other sign-in of the local operator: browsers, and other \
         terminals that hold an earlier session. The old key signs nobody in \
         from then on."
    ; `P
        "The PATs of the local operator are not ended, because programs hold \
         them. masc auth pat list shows them, and masc auth pat revoke ends \
         one."
    ]
  in
  Cmd.v
    (Cmd.info "rotate-local-key" ~doc ~man)
    Term.(
      const (fun base_path port -> rotate ~base_path ~port)
      $ Masc_cli_workspace.base_path
      $ Masc_cli_workspace.port)
;;
