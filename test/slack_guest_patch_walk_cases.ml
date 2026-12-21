(** A saved patch answers its Keeper's Slack guests: from the patch file and a
    message in the guest inbox to the reply in the thread. The patch is saved
    by the patch store and read by the server's lookup, and the walk and its
    review run as the server runs them, with stand-ins for the model runs
    only. *)

open Alcotest
open Masc
open Slack_guest_runner_rig
module Run = Keeper_patch_walk_run

let patch_text ~enabled =
  Printf.sprintf
    {|[patch]
name = "Guests"
enabled = %b
operator_authority = true

[[walks]]
id = "answer"
keeper = "%s"
review = "check"
instructions = "Answer the guest."

[[walks]]
id = "check"
keeper = "%s"
instructions = "Block what a guest may not read."

[[cables]]
id = "asks"
from = "keeper:%s.out.guest_message"
to = "walk:answer.in.run"

[[cables]]
id = "replies"
from = "walk:answer.out.answered"
to = "keeper:%s.in.guest_reply"
|}
    enabled
    engine_name
    engine_name
    engine_name
    engine_name
;;

let save ~base_path ~enabled =
  let doc =
    Patchbay_toml.parse_toml ~id:"guests" (patch_text ~enabled)
    |> Result.map_error Patchbay_toml.parse_error_to_string
    |> get "patch"
  in
  match
    Patchbay_toml.save_atomic
      ~config_root:(Config_dir_resolver.config_root_path_for_base_path ~base_path)
      ~caller:(Patchbay_toml.Operator (Patchbay_toml.Owner.of_string "operator"))
      ~existing:None
      ~group_members:(fun (_ : Patchbay_first_class.slug) -> [])
      ~is_operator_keeper:(String.equal engine_name)
      doc
  with
  | Ok () -> ()
  | Error (Patchbay_toml.Save_rejected detail) -> failf "save rejected: %s" detail
  | Error (Patchbay_toml.Save_unproduced_cables cables) ->
    failf
      "save: %s"
      (String.concat "; " (List.map Patchbay_toml.unproduced_cable_to_string cables))
  | Error (Patchbay_toml.Save_walk_refused refusals) ->
    failf "save: %s" (String.concat "; " (List.map Patchbay_walks.refusal_to_string refusals))
  | Error (Patchbay_toml.Save_storage_failed { detail; step = _ }) -> failf "save: %s" detail
;;

(* The walk answers the same each time, and its reviewer sends [verdict]. *)
let ground ~base_path ~given verdict () =
  let drive ~workspace:_ ~system_prompt:_ ~goal:_ ~tools:_ = Ok (Some "a reviewed answer") in
  let review_drive ~workspace:_ ~system_prompt:_ ~goal:_ ~tools =
    match
      List.find_opt
        (fun (tool : Agent_core.Tool.t) ->
           String.equal tool.schema.name Keeper_patch_walk_verdict.name)
        tools
    with
    | None -> fail "the reviewer was not given the verdict tool"
    | Some tool ->
      ignore (Agent_core.Tool.execute tool verdict : Agent_core.Types.tool_result);
      Ok Keeper_patch_walk_ending.Turn_ended
  in
  let host () =
    Run.For_testing.host
      ~name:engine_name
      ~runtime_id:"fixture.runtime"
      ~persona:""
      ~keeper_always_allow:false
  in
  Ok
    { Patchbay_walk_host.fork = (fun work -> work ())
    ; memory = (fun ~keeper:(_ : string) -> fail "neither walk reads memory")
    ; run =
        (fun ~patch_id walk ~memory ~reviewer ~event ~record_tool_call ->
          given := !given @ [ event ];
          Run.For_testing.run
            ~drive
            ~review_drive
            ?memory
            ?reviewer
            ~pool:(Run.For_testing.pool ~max_concurrent:1)
            ~base_path
            ~config_dir:None
            ~patch_id
            ~host
            walk
            ~event
            ~record_tool_call)
    }
;;

let passes = `Assoc [ "verdict", `String "pass" ]
let blocks = `Assoc [ "verdict", `String "block"; "reason", `String "secret" ]

let test_a_saved_patch_answers_its_keeper_s_guest () =
  with_base_path (fun env base_path ->
    Time_compat.set_clock (Eio.Stdenv.clock env);
    Fun.protect ~finally:Time_compat.clear_clock (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      Masc_test_deps.declare_fixture_keeper ~base_path ~sandbox_profile:None engine_name;
      let key = thread_key (message_ts 1) in
      let given = ref [] in
      let rig = rig () in
      let write n verdict =
        receive base_path (message key n);
        answer_all
          env
          base_path
          (deps
             ~patch_walk:
               (Server_slack_guest_patch_walk.find
                  ~ground:(ground ~base_path ~given verdict)
                  ~config)
             rig)
      in
      save ~base_path ~enabled:true;
      write 1 passes;
      write 2 blocks;
      check (list string) "the walk is given the message, then with what came before it"
        [ "<guest_message>\nguest 1\n</guest_message>"
        ; "<earlier_messages>\n<guest>\nguest 1\n</guest>\n<you>\na reviewed answer\n</you>\n\
           </earlier_messages>\n\n<guest_message>\nguest 2\n</guest_message>"
        ]
        !given;
      check_walked "the guest walk never ran" rig [];
      (* The patch is read again for each message. *)
      save ~base_path ~enabled:false;
      write 3 passes;
      check int "a patch that is off runs no walk" 2 (List.length !given);
      check_walked "and the guest walk answers" rig [ "guest 3" ];
      check_posted "the passed answer, a notice for the blocked one, the guest walk's" rig
        [ reply "a reviewed answer"
        ; ephemeral ~thread:(message_ts 1) Notice.Cannot_answer
        ; reply (answer_of "guest 3")
        ];
      check (list (pair string string)) "the blocked draft is in no conversation"
        [ "guest 1", "a reviewed answer"; "guest 3", answer_of "guest 3" ]
        (exchanges base_path key)))
;;

(* A patch the server set aside is no patch, and the guest walk answers. Where
   the patch folder does not open, nobody answers: the patch that names a
   reviewer may be in it. *)
let test_a_patch_set_aside_or_unread () =
  with_base_path (fun env base_path ->
    Time_compat.set_clock (Eio.Stdenv.clock env);
    Fun.protect ~finally:Time_compat.clear_clock (fun () ->
      let config = Workspace_utils.default_config base_path in
      ignore (Workspace.init config ~agent_name:None);
      Masc_test_deps.declare_fixture_keeper ~base_path ~sandbox_profile:None engine_name;
      let given = ref [] in
      let rig = rig () in
      let write n =
        receive base_path (message (thread_key (message_ts 1)) n);
        answer_all
          env
          base_path
          (deps
             ~patch_walk:
               (Server_slack_guest_patch_walk.find
                  ~ground:(ground ~base_path ~given passes)
                  ~config)
             rig)
      in
      let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path in
      let put path text =
        Out_channel.with_open_bin path (fun file -> output_string file text)
      in
      let patches = Patchbay_toml.patches_dir ~config_root in
      let file = Patchbay_toml.patch_file_path ~config_root ~id:"guests" in
      save ~base_path ~enabled:true;
      (* The same file with its reviewer taken out by hand. *)
      patch_text ~enabled:true
      |> String.split_on_char '\n'
      |> List.filter (fun line -> not (String.equal line "review = \"check\""))
      |> String.concat "\n"
      |> put file;
      write 1;
      Sys.rename patches (patches ^ ".away");
      put patches "not a folder";
      write 2;
      check (list string) "no patch's walk ran" [] !given;
      check_walked "the guest walk answered the first" rig [ "guest 1" ];
      check_posted "the guest walk's answer, then the notice" rig
        [ reply (answer_of "guest 1")
        ; ephemeral ~thread:(message_ts 1) Notice.Cannot_answer
        ]))
;;

let cases =
  [ test_case
      "a patch set aside or unread"
      `Quick
      test_a_patch_set_aside_or_unread
  ; test_case
      "a saved patch answers its Keeper's guest"
      `Quick
      test_a_saved_patch_answers_its_keeper_s_guest
  ]
;;
