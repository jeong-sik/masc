(* A token this server issues does not get into the public repository: the
   check that every pull request runs, scripts/ci/check-committed-secrets.py,
   stops at a file that holds one. The tokens here are drawn by the code that
   issues them, so a shape the check does not know fails this suite. *)

open Authz_types
module T = Authz_credential_token

let checker = "../scripts/ci/check-committed-secrets.py"

let id of_string text =
  match of_string text with
  | Ok id -> id
  | Error refused -> Alcotest.failf "id %S: %s" text (Authz_id.error_to_string refused)
;;

(* An id may hold every one of these letters. *)
let drawn () =
  [ T.Pat.to_string (T.Pat.draw (id Pat_id.of_string "laptop"))
  ; T.Service_credential.to_string
      (T.Service_credential.draw (id Service_credential_id.of_string "build_runner-1"))
  ; T.Player_credential.to_string
      (T.Player_credential.draw (id Player_credential_id.of_string "room:2.guest"))
  ]
;;

(* [T.read] names every kind of token, so a new kind does not compile here.
   Draw one of it above as well. *)
let kind token =
  match T.read token with
  | T.Pat_token _ -> "an access token"
  | T.Service_credential_token _ -> "a Service credential"
  | T.Player_credential_token _ -> "a Player credential"
  | T.Pat_malformed
  | T.Service_credential_malformed
  | T.Player_credential_malformed
  | T.No_prefix -> Alcotest.fail "a drawn token does not read back"
;;

(* The exit code and everything the program wrote. No git setting of the
   machine reaches it. *)
let run ~home program args =
  let env =
    [| "HOME=" ^ home
     ; "GIT_CONFIG_NOSYSTEM=1"
     ; "PATH=" ^ Option.value ~default:"/usr/bin:/bin" (Sys.getenv_opt "PATH")
    |]
  in
  let ((output, _, errors) as channels) =
    Unix.open_process_args_full program (Array.of_list (program :: args)) env
  in
  let written = In_channel.input_all output in
  let written = written ^ In_channel.input_all errors in
  match Unix.close_process_full channels with
  | Unix.WEXITED code -> code, written
  | Unix.WSIGNALED signal | Unix.WSTOPPED signal ->
    Alcotest.failf "%s ended on signal %d: %s" program signal written
;;

(* What the check answers about a repository whose one file holds [lines]. *)
let answer_about lines =
  let root = Filename.temp_dir "committed-secret-check-" "" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree root)
    (fun () ->
       let git args =
         match run ~home:root "git" ("-C" :: root :: args) with
         | 0, _ -> ()
         | code, written -> Alcotest.failf "git ended with %d: %s" code written
       in
       git [ "init"; "--quiet" ];
       Out_channel.with_open_bin (Filename.concat root "notes.md") (fun file ->
         List.iter (fun line -> Out_channel.output_string file (line ^ "\n")) lines);
       git [ "add"; "notes.md" ];
       run ~home:root "python3" [ checker; "--root"; root ])
;;

let a_token_is_refused () =
  let tokens = drawn () in
  let code, written =
    answer_about (List.map (fun token -> "export MASC_TOKEN=" ^ token) tokens)
  in
  Alcotest.(check int) "the check refuses the file" 1 code;
  List.iteri
    (fun index token ->
       let kind = kind token in
       let line = Printf.sprintf "notes.md:%d " (index + 1) in
       Alcotest.(check bool)
         (kind ^ " is found on its line")
         true
         (String.includes ~affix:line written);
       Alcotest.(check bool)
         (kind ^ " is not printed")
         false
         (String.includes ~affix:token written))
    tokens
;;

let a_text_without_a_secret_passes () =
  let code, written =
    answer_about
      [ "Authorization: Bearer mpat_<id>.<secret>"
      ; "a shortened example: mpat_laptop.0123456789abcdef"
      ; "a masked one: msvc_build_runner-1.[REDACTED]"
      ; "a file named by its digest: compat_blob." ^ String.make 64 'a'
      ]
  in
  Alcotest.(check int) written 0 code
;;

let () =
  Alcotest.run
    "committed secret check"
    [ ( "tokens this server issues"
      , [ Alcotest.test_case "a file that holds one is refused" `Quick a_token_is_refused
        ; Alcotest.test_case
            "a text without a secret passes"
            `Quick
            a_text_without_a_secret_passes
        ] )
    ]
;;
