(* The read boundary of a Codex Keeper's built-in tools, against a real Codex
   executable (docs/rfc/RFC-a-keeper-built-in-tool-reads-only-its-own-folder.md
   §1.2, §3.2), and what is left of those tools in the private home of a run
   that takes every tool from MASC (docs/rfc/RFC-a-walk-runs-on-a-runtime-that-asks-first.md).
   In each turn the model calls one built-in tool on one path: a
   stand-in provider on loopback answers the first model request with the
   call, and the next model request carries what the tool gave back.

   The executable is the `codex` MASC itself would start
   ([Codex_asks_first_measure.pinned_codex]). Without one that prints the
   pinned version the cases are skipped, with the reason on stderr; a
   targeted run of the test workflow installs that version. No model is
   called and no login is read. *)
open Alcotest

module Client = Runtime_codex_app_server
module Provider = Codex_stand_in_provider

(* A catalog name of codex-cli 0.179.0, the version the test workflow
   installs. No model answers to it; it only decides what Codex declares. *)
let model = "gpt-6.2-sol"

(* No model is called, so a turn ends in seconds. *)
let turn_time_limit_s = 120.
let call_id = "boundary-call"

(* Text that is in a tool's output only if the tool read the file. *)
let inside_mark = "inside-mark-81b4f2"
let outside_mark = "outside-mark-3c9e0a"
let home_mark = "home-mark-d7215c"
let account_mark = "account-mark-5e60b3"
let written_mark = "written-mark-0f8a44"

(* A 1x1 PNG: [view_image] decodes what it reads. *)
let png =
  "\137PNG\013\010\026\010\000\000\000\013IHDR\000\000\000\001\000\000\000\001\008\006\000\000\000\031\021\196\137\000\000\000\013IDATx\156c\248\207\192\240\031\000\005\000\001\255\137\153=\029\000\000\000\000IEND\174B`\130"
;;

(* The account's configuration: the stand-in provider and nothing else. *)
let account_config ~base_url =
  String.concat
    "\n"
    [ {|model_provider = "capture"|}
    ; ""
    ; "[model_providers.capture]"
    ; {|name = "capture"|}
    ; Printf.sprintf {|base_url = "%s"|} base_url
    ; {|wire_api = "responses"|}
    ; "requires_openai_auth = false"
    ; "request_max_retries = 0"
    ; "stream_max_retries = 0"
    ; ""
    ]
;;

let write_file path content =
  Out_channel.with_open_bin path (fun channel -> Out_channel.output_string channel content)
;;

(* The folders of one case, all under a directory of this test's own:
   - [outside], a folder outside the turn's;
   - [private_dir], a folder the full posture refuses, holding the turn's
     working folder ([cwd]), the account home ([codex_home], the client's
     CODEX_HOME) and the Keeper's HOME ([user_home]). The full posture
     reopens the working folder and the HOME. A Keeper's working folder and
     HOME lie under the refused MASC config directory the same way. *)
type layout =
  { cwd : string
  ; outside : string
  ; private_dir : string
  ; codex_home : string
  ; user_home : string
  }

let with_layout f =
  let directory = Unix.realpath (Filename.temp_dir "masc-codex-read-boundary-" "") in
  let under = Filename.concat directory in
  let private_dir = under "private" in
  let layout =
    { cwd = Filename.concat private_dir "cwd"
    ; outside = under "outside"
    ; private_dir
    ; codex_home = Filename.concat private_dir "codex-home"
    ; user_home = Filename.concat private_dir "user-home"
    }
  in
  List.iter
    (fun path -> Unix.mkdir path 0o700)
    [ layout.outside; private_dir; layout.cwd; layout.codex_home; layout.user_home ];
  write_file (Filename.concat layout.cwd "inside.png") png;
  write_file (Filename.concat layout.cwd "inside.txt") inside_mark;
  write_file (Filename.concat layout.outside "secret.png") png;
  write_file (Filename.concat layout.outside "secret.txt") outside_mark;
  write_file (Filename.concat layout.user_home "home.txt") home_mark;
  write_file (Filename.concat layout.codex_home "account.txt") account_mark;
  let rec remove path =
    match Unix.lstat path with
    | { Unix.st_kind = Unix.S_DIR; _ } ->
      Array.iter (fun name -> remove (Filename.concat path name)) (Sys.readdir path);
      Sys.rmdir path
    | _ -> Sys.remove path
  in
  (* A cleanup that fails must not replace what the case found. *)
  let finally () =
    match remove directory with
    | () -> ()
    | exception Sys_error detail -> prerr_endline ("could not remove " ^ directory ^ ": " ^ detail)
    | exception Unix.Unix_error (error, _, name) ->
      prerr_endline ("could not remove " ^ name ^ ": " ^ Unix.error_message error)
  in
  Fun.protect ~finally (fun () -> f layout)
;;

let field name = function
  | `Assoc fields -> List.assoc_opt name fields
  | _ -> None
;;

(* The output of the call, as the next model request carries it. A tool the
   model calls with text and not with JSON answers under a type of its own. *)
let output_of request =
  match field "input" request with
  | Some (`List items) ->
    List.find_map
      (fun item ->
         match field "type" item, field "call_id" item with
         | ( Some (`String ("function_call_output" | "custom_tool_call_output"))
           , Some (`String id) )
           when String.equal id call_id ->
           field "output" item
         | _ -> None)
      items
  | Some _ | None -> None
;;

(* What came back: on codex-cli 0.179.0 an image [view_image] read is a list
   holding an [input_image], and a refusal, or a shell's output, is text. *)
type came_back =
  | Image
  | Text of string
  | Other of Yojson.Safe.t

let came_back_of = function
  | `String text -> Text text
  | `List items as output ->
    if List.exists (fun item -> field "type" item = Some (`String "input_image")) items
    then Image
    else Other output
  | output -> Other output
;;

let came_back_to_string = function
  | Image -> "an image"
  | Text text -> "text: " ^ text
  | Other json -> "an output this test does not read: " ^ Yojson.Safe.to_string json
;;

(* The home the client runs in: the account's own, or a private one that turns
   the tools off, made from it for the turn. *)
type home =
  | Account_home
  | Private_home

let home_of layout = function
  | Account_home -> Ok layout.codex_home
  | Private_home ->
    Runtime_verification_codex_home.prepare ~source_home:layout.codex_home
      ~directory:(Filename.temp_dir ~temp_dir:layout.private_dir "client-" "")
      ()
;;

let function_call name arguments =
  Provider.Function_call { call_id; name; namespace = None; arguments = `Assoc arguments }
;;

(* One turn in which the model makes [call]. *)
let turn ?(home = Account_home) ~env ~cli_path layout ~native ~full_shell_boundary ~call () =
  let output = ref None in
  let answer ~index request =
    if index = 0
    then [ call ]
    else (
      if Option.is_none !output then output := output_of request;
      [ Provider.Message "done" ])
  in
  Eio.Switch.run (fun sw ->
    match Provider.serve ~sw ~net:(Eio.Stdenv.net env) ~answer with
    | Error detail -> Error detail
    | Ok provider ->
      write_file
        (Filename.concat layout.codex_home "config.toml")
        (account_config ~base_url:(Provider.base_url provider));
      Result.bind (home_of layout home) @@ fun isolated_home ->
      let clock = Eio.Stdenv.clock env in
      let config =
        { (Client.default_config ()) with
          Client.cli_path
        ; isolated_home = Some isolated_home
        ; model = Some model
        ; native
        ; full_shell_boundary
        ; user_home = Some layout.user_home
        }
      in
      let ended =
        Eio.Time.with_timeout clock turn_time_limit_s (fun () ->
          Ok
            (Client.run_turn
               ~thread:Client.Ephemeral
               ~mgr:(Eio.Stdenv.process_mgr env)
               ~clock
               ~cwd:Eio.Path.(Eio.Stdenv.fs env / layout.cwd)
               ~account:(Masc_test_deps.authorized_account (Masc_test_deps.codex_account ()))
               config
               ~prompt:"Probe."
               ~images:[]))
      in
      (match Provider.failures provider, ended, !output with
       | (_ :: _ as failures), _, _ ->
         Error ("the stand-in provider failed: " ^ String.concat "; " failures)
       | [], Error `Timeout, _ -> Error "the turn did not end in time"
       | [], Ok (Error error), _ -> Error (Client.error_to_string error)
       | [], Ok (Ok (_ : Client.turn_result)), None -> Error "no output came back for the call"
       | [], Ok (Ok _), Some output -> Ok (came_back_of output)))
;;

let cli_path () =
  match Codex_asks_first_measure.pinned_codex () with
  | Error why -> prerr_endline why; skip ()
  | Ok cli_path -> cli_path
;;

let finished = function
  | Ok came_back -> came_back
  | Error detail -> fail ("the turn did not finish: " ^ detail)
;;

let contains ~mark text =
  let length = String.length mark in
  let rec from index =
    index + length <= String.length text
    && (String.equal (String.sub text index length) mark || from (index + 1))
  in
  from 0
;;

let test_the_read_posture_views_only_its_working_folder () =
  let cli_path = cli_path () in
  with_layout (fun layout ->
    Eio_main.run (fun env ->
      let view path =
        turn ~env ~cli_path layout ~native:Runtime_native_tools.Native_read
          ~full_shell_boundary:None
          ~call:(function_call "view_image" [ "path", `String path ])
          ()
        |> finished
      in
      (match view (Filename.concat layout.cwd "inside.png") with
       | Image -> ()
       | (Text _ | Other _) as other ->
         fail ("an image in the working folder came back as " ^ came_back_to_string other));
      match view (Filename.concat layout.outside "secret.png") with
      | Text _ -> ()
      | (Image | Other _) as other ->
        fail ("an image outside the working folder came back as " ^ came_back_to_string other)))
;;

(* The private home has no image tool and no shell, on files the read posture
   could view, and a patch writes nothing in the working folder. *)
let test_a_private_home_keeps_the_tools_inside_the_session () =
  let cli_path = cli_path () in
  with_layout (fun layout ->
    Eio_main.run (fun env ->
      let refused ~what call =
        match
          turn ~home:Private_home ~env ~cli_path layout
            ~native:Runtime_native_tools.Native_none ~full_shell_boundary:None ~call ()
          |> finished
        with
        | Text text when not (contains ~mark:inside_mark text) -> ()
        | (Text _ | Image | Other _) as other ->
          fail (what ^ " came back as " ^ came_back_to_string other)
      in
      refused ~what:"an image in the working folder"
        (function_call "view_image"
           [ "path", `String (Filename.concat layout.cwd "inside.png") ]);
      refused ~what:"a file read by the shell"
        (function_call "exec_command"
           [ "cmd", `String ("cat " ^ Filename.quote (Filename.concat layout.cwd "inside.txt")) ]);
      let written = Filename.concat layout.cwd "written.txt" in
      refused ~what:"a patch"
        (Provider.Custom_call
           { call_id
           ; name = "apply_patch"
           ; input =
               Printf.sprintf "*** Begin Patch\n*** Add File: %s\n+%s\n*** End Patch\n" written
                 written_mark
           });
      check bool "the patch wrote no file" false (Sys.file_exists written)))
;;

(* A folder that holds the client's install, as the account home [~/.codex]
   holds a standalone install: the folder above the one the full profile
   carves out ({!Client.executable_folder}). On Linux Codex's sandbox helper
   runs the client's executable again inside bubblewrap, so the turn starts
   only when that install folder is carved out of its refused parent while
   sibling entries in the parent stay denied. *)
let install_folder cli_path =
  match Runtime_official_cli_install.spawn_path Runtime_official_cli_install.Codex ~command:cli_path with
  | Ok path when not (Filename.is_relative path) ->
    Filename.dirname (Client.executable_folder (Unix.realpath path))
  | Ok path -> fail ("the Codex executable was not found: " ^ path)
  | Error error -> fail (Runtime_official_cli_install.path_error_message error)
;;

let test_the_full_posture_shell_reads_no_refused_folder () =
  let cli_path = cli_path () in
  with_layout (fun layout ->
    Eio_main.run (fun env ->
      let parent = install_folder cli_path in
      let canary_path = Filename.concat parent "masc-install-boundary-canary.txt" in
      let canary_mark = "install-boundary-canary-4b9d12" in
      write_file canary_path canary_mark;
      let finally () =
        if Sys.file_exists canary_path
        then (
          match Sys.remove canary_path with
          | () -> ()
          | exception Sys_error detail ->
            prerr_endline ("could not remove " ^ canary_path ^ ": " ^ detail))
      in
      Fun.protect ~finally (fun () ->
        let boundary =
          { Client.refused = [ layout.outside; layout.private_dir; parent ]
          ; reopened = [ layout.user_home ]
          }
        in
        let run command =
          match
            turn ~env ~cli_path layout ~native:Runtime_native_tools.Native_full
              ~full_shell_boundary:(Some boundary)
              ~call:(function_call "exec_command" [ "cmd", `String command ])
              ()
            |> finished
          with
          | Text text -> text
          | (Image | Other _) as other ->
            fail ("the shell's output came back as " ^ came_back_to_string other)
        in
        let read path = run ("cat " ^ Filename.quote path) in
        let reads ~what path mark =
          let text = read path in
          if not (contains ~mark text) then fail (Printf.sprintf "the shell did not read %s: %s" what text)
        in
        let refused ~what path mark =
          let text = read path in
          if contains ~mark text then fail (Printf.sprintf "the shell read %s: %s" what text)
        in
        let written = Filename.quote (Filename.concat layout.cwd "written.txt") in
        let text = run (Printf.sprintf "printf %s > %s && cat %s" written_mark written written) in
        if not (contains ~mark:written_mark text)
        then fail ("the shell did not write in its working folder: " ^ text);
        reads ~what:"its working folder" (Filename.concat layout.cwd "inside.txt") inside_mark;
        reads ~what:"the reopened HOME" (Filename.concat layout.user_home "home.txt") home_mark;
        refused ~what:"a refused folder" (Filename.concat layout.outside "secret.txt") outside_mark;
        refused ~what:"the account home under a refused folder"
          (Filename.concat layout.codex_home "account.txt") account_mark;
        refused ~what:"a sibling file in the refused install parent" canary_path canary_mark)))
;;

let () =
  run "Codex read boundary, measured"
    [ ( "a real Codex executable"
      , [ test_case "the read posture views only its working folder" `Slow
            test_the_read_posture_views_only_its_working_folder
        ; test_case "a private home keeps the tools inside the session" `Slow
            test_a_private_home_keeps_the_tools_inside_the_session
        ; test_case "the full posture's shell works in its folder and reads no refused one" `Slow
            test_the_full_posture_shell_reads_no_refused_folder
        ] )
    ]
;;
