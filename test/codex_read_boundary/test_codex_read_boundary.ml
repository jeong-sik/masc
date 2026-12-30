(* The built-in tools of a Codex client, against a real Codex executable: what
   a Keeper's own ones can read
   (docs/rfc/RFC-a-keeper-built-in-tool-reads-only-its-own-folder.md §1.2,
   §3.2), that what a command leaves in its HOME runs in the sandbox only
   (§3.2), that a command does not get the key of the account (§3.2), and
   that a run that takes every tool from MASC is offered none
   (docs/rfc/RFC-a-walk-runs-on-a-runtime-that-asks-first.md §4). A
   stand-in provider on loopback answers the first model request with calls,
   and the next model request carries what the tools gave back.

   The executable is the `codex` MASC itself would start
   ([Pinned_codex.executable]). Without one that prints the
   pinned version the cases are skipped, with the reason on stderr; a
   targeted run of the test workflow installs that version. No model is
   called and no login is read. *)
open Alcotest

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
     CODEX_HOME), the client's HOME ([client_home]) and the HOME of its
     commands ([shell_home]). The full posture reopens the working folder and
     the commands' HOME. A Keeper's folders lie under the refused MASC config
     directory the same way. *)
type layout =
  { cwd : string
  ; outside : string
  ; private_dir : string
  ; codex_home : string
  ; client_home : string
  ; shell_home : string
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
    ; client_home = Filename.concat private_dir "client-home"
    ; shell_home = Filename.concat private_dir "shell-home"
    }
  in
  List.iter
    (fun path -> Unix.mkdir path 0o700)
    [ layout.outside; private_dir; layout.cwd; layout.codex_home; layout.client_home
    ; layout.shell_home
    ];
  write_file (Filename.concat layout.cwd "inside.png") png;
  write_file (Filename.concat layout.cwd "inside.txt") inside_mark;
  write_file (Filename.concat layout.outside "secret.png") png;
  write_file (Filename.concat layout.outside "secret.txt") outside_mark;
  write_file (Filename.concat layout.shell_home "home.txt") home_mark;
  write_file (Filename.concat layout.codex_home "account.txt") account_mark;
  let finally () =
    match Fs_compat.remove_tree directory with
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

(* The output of a call, as the next model request carries it. A tool the
   model calls with text and not with JSON answers under a type of its own. *)
let output_of ?(call_id = call_id) request =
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

(* One turn against the stand-in provider. [answer] is what the model says to
   each request, and [account_config] what the account's home configures.
   [account] is taken once that configuration is written: which keys of the
   environment an account gets is read from it. *)
let run_turn ?(model = model) ?(account_config = account_config)
    ?(account = fun () -> Masc_test_deps.codex_account ()) ?(dynamic_tools = []) ~env
    ~cli_path layout ~native ~full_shell_boundary ~answer () =
  Eio.Switch.run (fun sw ->
    match Provider.serve ~sw ~net:(Eio.Stdenv.net env) ~answer with
    | Error detail -> Error detail
    | Ok provider ->
      write_file
        (Filename.concat layout.codex_home "config.toml")
        (account_config ~base_url:(Provider.base_url provider));
      let clock = Eio.Stdenv.clock env in
      let config =
        { (Runtime_codex_config.default_config ()) with
          Runtime_codex_config.cli_path
        ; isolated_home = Some layout.codex_home
        ; model = Some model
        ; native
        ; full_shell_boundary
        ; user_home = Some layout.client_home
        }
      in
      let ended =
        Eio.Time.with_timeout clock turn_time_limit_s (fun () ->
          Ok
            (Runtime_codex_app_server.run_turn
               ~thread:Runtime_codex_config.Ephemeral
               ~dynamic_tools
               ~mgr:(Eio.Stdenv.process_mgr env)
               ~clock
               ~cwd:Eio.Path.(Eio.Stdenv.fs env / layout.cwd)
               ~account:(Masc_test_deps.authorized_account (account ()))
               config
               ~prompt:"Probe."
               ~images:[]))
      in
      (match Provider.failures provider, ended with
       | (_ :: _ as failures), _ ->
         Error ("the stand-in provider failed: " ^ String.concat "; " failures)
       | [], Error `Timeout -> Error "the turn did not end in time"
       | [], Ok (Error error) -> Error (Runtime_codex_error.error_to_string error)
       | [], Ok (Ok (_ : Runtime_codex_turn.turn_result)) -> Ok ()))
;;

(* One turn in which the model calls [name] with [arguments]. *)
let turn ?account_config ?account ~env ~cli_path layout ~native ~full_shell_boundary ~name
    ~arguments =
  let output = ref None in
  let answer ~index request =
    if index = 0
    then [ Provider.Function_call { call_id; name; namespace = None; arguments } ]
    else (
      if Option.is_none !output then output := output_of request;
      [ Provider.Message "done" ])
  in
  Result.bind
    (run_turn ?account_config ?account ~env ~cli_path layout ~native ~full_shell_boundary ~answer ())
    (fun () ->
    match !output with
    | None -> Error "no output came back for the call"
    | Some output -> Ok (came_back_of output))
;;

let cli_path () =
  match Pinned_codex.executable () with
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
          ~full_shell_boundary:None ~name:"view_image"
          ~arguments:(`Assoc [ "path", `String path ])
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

(* A made-up ChatGPT login, good for a day. On such a login Codex offers its
   image tool too, which it does not offer on an API key. Nobody reads it but
   Codex: every address the configuration below names is the stand-in's. *)
let chatgpt_login () =
  let now = Unix.gettimeofday () in
  let part json =
    Base64.encode_string ~pad:false ~alphabet:Base64.uri_safe_alphabet
      (Yojson.Safe.to_string json)
  in
  let token =
    String.concat
      "."
      [ part (`Assoc [ "alg", `String "none"; "typ", `String "JWT" ])
      ; part
          (`Assoc
             [ "exp", `Int (int_of_float now + 86_400)
             ; "email", `String "made-up@example.invalid"
             ; ( "https://api.openai.com/auth"
               , `Assoc
                   [ "chatgpt_account_id", `String Provider.account_id
                   ; "chatgpt_user_id", `String "made-up-user"
                   ; "chatgpt_plan_type", `String "pro"
                   ] )
             ])
      ; part (`String "made-up")
      ]
  in
  let { Unix.tm_year; tm_mon; tm_mday; tm_hour; tm_min; tm_sec; _ } = Unix.gmtime now in
  Yojson.Safe.to_string
    (`Assoc
       [ "auth_mode", `String "chatgpt"
       ; "OPENAI_API_KEY", `Null
       ; ( "tokens"
         , `Assoc
             [ "id_token", `String token
             ; "access_token", `String token
             ; "refresh_token", `String "made-up"
             ; "account_id", `String Provider.account_id
             ] )
       ; ( "last_refresh"
         , `String
             (Printf.sprintf "%04d-%02d-%02dT%02d:%02d:%02dZ" (tm_year + 1900) (tm_mon + 1)
                tm_mday tm_hour tm_min tm_sec) )
       ])
;;

(* OpenAI's own provider at the stand-in's address. On a ChatGPT login Codex
   compresses a model request, and the stand-in reads plain JSON. *)
let chatgpt_config ~base_url =
  String.concat
    "\n"
    [ Printf.sprintf {|openai_base_url = "%s"|} base_url
    ; Printf.sprintf {|chatgpt_base_url = "%s/backend-api"|} base_url
    ; "[features]"
    ; "enable_request_compression = false"
    ; ""
    ]
;;

(* The tools a model request offers: in [tools], and for a model that takes
   them in its input, in an [additional_tools] item. A namespace holds tools
   of its own. A tool without a name is one the provider runs, and its type
   says which. *)
let offered_by request =
  let rec names = function
    | `List tools -> List.concat_map names tools
    | json ->
      (match field "tools" json, field "name" json, field "type" json with
       | Some nested, _, _ -> names nested
       | None, Some (`String name), _ | None, None, Some (`String name) -> [ name ]
       | None, _, _ -> [ Yojson.Safe.to_string json ])
  in
  let of_field json =
    match field "tools" json with
    | None | Some `Null -> []
    | Some tools -> names tools
  in
  of_field request
  @
  match field "input" request with
  | Some (`List items) ->
    List.concat_map
      (fun item ->
         if field "type" item = Some (`String "additional_tools") then of_field item else [])
      items
  | Some _ | None -> []
;;

let agents_mark = "agents-mark-5b7e13"

(* A run that takes every tool from MASC, on a ChatGPT login in a home with an
   AGENTS.md. The model is offered MASC's tool alone, a call of any other name
   finds nothing, and the home's AGENTS.md is not in what the model reads. The
   read posture shows that the same login offers more, so the check can tell. *)
let test_a_run_with_no_native_tool_is_offered_masc_tools_only () =
  let cli_path = cli_path () in
  with_layout (fun layout ->
    write_file (Filename.concat layout.codex_home "auth.json") (chatgpt_login ());
    write_file (Filename.concat layout.codex_home "AGENTS.md") agents_mark;
    let written = Filename.concat layout.cwd "written.txt" in
    let masc_tool = "masc_verdict" in
    Eio_main.run (fun env ->
      let run ~model ~native =
        let requests = ref [] in
        let heard = ref 0 in
        let tool : Runtime_codex_turn.dynamic_tool =
          { name = masc_tool
          ; description = "Record a verdict."
          ; input_schema = `Assoc [ "type", `String "object" ]
          ; loading = Runtime_official_client_tool.Upfront
          ; result_bound = Runtime_official_client_tool.Unbounded
          ; execution_mode = (fun _ -> Agent_core.Tool_contract.Serial)
          ; call_effect = Agent_core.Tool.(Always Effect_possible)
          ; call =
              (fun ~call_id:_ _ ->
                incr heard;
                { success = true
                ; content = "recorded"
                ; content_blocks = None
                ; abort_turn = None
                ; on_response_sent = None
                })
          }
        in
        let call call_id name arguments =
          Provider.Function_call { call_id; name; namespace = None; arguments = `Assoc arguments }
        in
        let answer ~index request =
          requests := request :: !requests;
          if index > 0
          then [ Provider.Message "done" ]
          else
            [ call "image" "view_image"
                [ "path", `String (Filename.concat layout.cwd "inside.png") ]
            ; call "shell" "exec_command"
                [ "cmd", `String ("cat " ^ Filename.quote (Filename.concat layout.cwd "inside.txt")) ]
            ; Provider.Custom_call
                { call_id = "patch"
                ; name = "apply_patch"
                ; input =
                    Printf.sprintf "*** Begin Patch\n*** Add File: %s\n+%s\n*** End Patch\n"
                      written written_mark
                }
            ; call "masc" masc_tool []
            ]
        in
        match
          run_turn ~model ~account_config:chatgpt_config ~dynamic_tools:[ tool ] ~env ~cli_path
            layout ~native ~full_shell_boundary:None ~answer ()
        with
        | Error detail -> fail ("the turn did not finish: " ^ detail)
        | Ok () -> List.rev !requests, !heard
      in
      List.iter
        (fun model ->
           (match run ~model ~native:Runtime_native_tools.Native_none with
            | (first :: second :: _ as requests), heard ->
              check (list string) (model ^ " is offered MASC's tool alone") [ masc_tool ]
                (offered_by first);
              check int (model ^ ": MASC's tool ran") 1 heard;
              List.iter
                (fun call_id ->
                   match Option.map came_back_of (output_of ~call_id second) with
                   | Some (Text text) when not (contains ~mark:inside_mark text) -> ()
                   | Some ((Text _ | Image | Other _) as other) ->
                     fail (model ^ ": " ^ call_id ^ " came back as " ^ came_back_to_string other)
                   | None -> fail (model ^ ": nothing came back for " ^ call_id))
                [ "image"; "shell"; "patch" ];
              check bool (model ^ ": the patch wrote no file") false (Sys.file_exists written);
              check bool (model ^ ": no request holds the home's AGENTS.md") false
                (List.exists
                   (fun request -> contains ~mark:agents_mark (Yojson.Safe.to_string request))
                   requests)
            | requests, _ ->
              failf "%s: expected two model requests, got %d" model (List.length requests));
           match run ~model ~native:Runtime_native_tools.Native_read with
           | first :: _, _ ->
             check bool (model ^ " is offered more under the read posture") true
               (List.exists (fun name -> not (String.equal name masc_tool)) (offered_by first))
           | [], _ -> fail (model ^ ": the read posture made no model request"))
        [ model; "gpt-5.5" ]))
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
    Filename.dirname (Runtime_codex_process.executable_folder (Unix.realpath path))
  | Ok path -> fail ("the Codex executable was not found: " ^ path)
  | Error error -> fail (Runtime_official_cli_install.path_error_message error)
;;

(* What a command of the full posture's shell prints. *)
let full_shell ?account_config ?account ~env ~cli_path layout ~refused command =
  match
    turn ?account_config ?account ~env ~cli_path layout ~native:Runtime_native_tools.Native_full
      ~full_shell_boundary:(Some { Runtime_codex_config.refused; home = layout.shell_home })
      ~name:"exec_command"
      ~arguments:(`Assoc [ "cmd", `String command ])
    |> finished
  with
  | Text text -> text
  | (Image | Other _) as other -> fail ("the shell's output came back as " ^ came_back_to_string other)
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
        let run =
          full_shell ~env ~cli_path layout ~refused:[ layout.outside; layout.private_dir; parent ]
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
        reads ~what:"the reopened HOME" (Filename.concat layout.shell_home "home.txt") home_mark;
        refused ~what:"a refused folder" (Filename.concat layout.outside "secret.txt") outside_mark;
        (* It lies in the temporary folder, where the shell may write. *)
        let planted = Filename.concat layout.outside "planted.txt" in
        let text = run (Printf.sprintf "echo planted > %s" (Filename.quote planted)) in
        if Sys.file_exists planted then fail ("the shell wrote in a refused folder: " ^ text);
        refused ~what:"the account home under a refused folder"
          (Filename.concat layout.codex_home "account.txt") account_mark;
        refused ~what:"a sibling file in the refused install parent" canary_path canary_mark)))
;;

(* Codex runs the user's shell by itself, outside its sandbox, when a session
   starts, and that shell reads the start-up files of its HOME. A command may
   have left such files in the HOME the commands have; what is in them must
   stay in the sandbox, as the command itself did. *)
let start_up_files =
  [ ".zshenv"; ".zprofile"; ".zshrc"; ".zlogin"; ".profile"; ".bash_profile"; ".bashrc" ]
;;

let test_start_up_files_a_command_left_run_in_the_sandbox () =
  let cli_path = cli_path () in
  with_layout (fun layout ->
    let ran = Filename.concat layout.outside "ran" in
    List.iter
      (fun name ->
         write_file (Filename.concat layout.shell_home name)
           (Printf.sprintf "echo %s 2>/dev/null >> %s\n" name (Filename.quote ran)))
      start_up_files;
    Eio_main.run (fun env ->
      (* The commands do have that HOME. The wait leaves Codex's own shell the
         time to end. *)
      let text =
        full_shell ~env ~cli_path layout ~refused:[ layout.outside; layout.private_dir ]
          "echo \"HOME is $HOME\"; sleep 3"
      in
      if not (contains ~mark:("HOME is " ^ layout.shell_home) text)
      then fail ("the commands have another HOME: " ^ text);
      if Sys.file_exists ran
      then
        failf "outside the sandbox ran: %s" (In_channel.with_open_bin ran In_channel.input_all)))
;;

(* The account's provider takes its key and three headers from the
   environment, so the client has all four: without the key Codex refuses the
   turn before it asks the model. A command gets only the one whose name holds
   none of KEY, SECRET and TOKEN, which also shows that a command does inherit
   what the client has. *)
let account_key = "OPENAI_API_KEY", "account-key-2a7f90"
let account_secret = "FIXTURE_SECRET", "account-secret-5c1e33"
let account_token = "FIXTURE_TOKEN", "account-token-8b40d6"
let account_region = "FIXTURE_REGION", "account-region-e91f27"

let config_with_a_key ~base_url =
  let header (name, _) = Printf.sprintf "\"x-%s\" = \"%s\"" name name in
  account_config ~base_url
  ^ Printf.sprintf "env_key = \"%s\"\nenv_http_headers = { %s }\n" (fst account_key)
      (String.concat ", " (List.map header [ account_secret; account_token; account_region ]))
;;

let test_a_command_does_not_get_the_key_of_the_account () =
  let cli_path = cli_path () in
  with_layout (fun layout ->
    let with_variables =
      List.fold_right
        (fun (name, value) run () -> Masc_test_deps.with_process_env name (Some value) run)
        [ account_key; account_secret; account_token; account_region ]
    in
    with_variables (fun () ->
      Eio_main.run (fun env ->
        let text =
          full_shell ~account_config:config_with_a_key
            ~account:(fun () -> Masc_test_deps.codex_account ~home:layout.codex_home ())
            ~env ~cli_path layout ~refused:[ layout.outside; layout.private_dir ]
            "echo \"HOME is $HOME\"; env"
        in
        if not (contains ~mark:("HOME is " ^ layout.shell_home) text)
        then fail ("the command did not run: " ^ text);
        List.iter
          (fun (name, value) ->
            if contains ~mark:value text then failf "the command has the account's %s: %s" name text)
          [ account_key; account_secret; account_token ];
        let name, value = account_region in
        if not (contains ~mark:value text)
        then failf "the command does not inherit %s: %s" name text))
      ())
;;

let () =
  run "Codex read boundary, measured"
    [ ( "a real Codex executable"
      , [ test_case "the read posture views only its working folder" `Slow
            test_the_read_posture_views_only_its_working_folder
        ; test_case "a run with no native tool is offered MASC's tools only" `Slow
            test_a_run_with_no_native_tool_is_offered_masc_tools_only
        ; test_case "the full posture's shell works in its folder and reads no refused one" `Slow
            test_the_full_posture_shell_reads_no_refused_folder
        ; test_case "a start-up file a command left runs in the sandbox only" `Slow
            test_start_up_files_a_command_left_run_in_the_sandbox
        ; test_case "a command does not get the key of the account" `Slow
            test_a_command_does_not_get_the_key_of_the_account
        ] )
    ]
;;
