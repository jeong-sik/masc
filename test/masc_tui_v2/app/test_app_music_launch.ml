open Masc_tui_core
open Masc_tui_store
open Masc_tui_app
open Test_app_fixture

let test_music_launch_args () =
  let base_path = "/ws" in
  let music_dir =
    Filename.concat
      (Common.masc_dir_from_base_path ~base_path)
      Common.tui_music_dirname
  in
  let roots =
    [
      "--project-root";
      Filename.concat music_dir "projects";
      "--session-root";
      Filename.concat music_dir "sessions";
    ]
  in
  Alcotest.(check (result (list string) string)) "workbench" (Ok ("--music" :: roots))
    (Music_launch.args ~base_path:(Ok base_path) (Music_launch.Workbench None));
  Alcotest.(check (result (list string) string)) "midi import"
    (Ok ("--midi-file" :: "/tmp/a.mid" :: roots))
    (Music_launch.args ~base_path:(Ok base_path) (Music_launch.Import_midi "/tmp/a.mid"));
  Alcotest.(check (list string)) "read-only midi audio synthesis takes no library roots"
    [ "--midi-file"; "/tmp/a.mid"; "--audio"; "/tmp/a.wav" ]
    (Music_launch.midi_audio_args ~midi_path:"/tmp/a.mid" ~wav_path:"/tmp/a.wav");
  Alcotest.(check (result (list string) string)) "score view takes no library roots"
    (Ok
       [ "--bundle"; "/tmp/s.json"; "--index"; "2"; "--cell-width"; "9";
         "--cell-height"; "18" ])
    (Music_launch.args ~base_path:(Ok base_path)
       (Music_launch.Score
          { bundle = "/tmp/s.json"; index = 2; cell_pixels = (9, 18) }));
  let refused program ~cell_pixels =
    let called = ref false in
    let result =
      Music_launch.with_launch ~cell_pixels program (fun _ ->
          called := true;
          Ok ())
    in
    Alcotest.(check bool) "a refused launch never reaches the viewer" false
      !called;
    Alcotest.(check bool) "a refused launch is an error" true
      (Result.is_error result)
  in
  refused (Cmd.Music_import_midi "/nonexistent/masc-music-launch.mid")
    ~cell_pixels:None;
  refused (Cmd.Music_import_midi (Filename.get_temp_dir_name ()))
    ~cell_pixels:None;
  Alcotest.(check (result unit string)) "the missing file is named"
    (Error "MIDI file not found: /nonexistent/masc-music-launch.mid")
    (Music_launch.with_launch ~cell_pixels:None
       (Cmd.Music_import_midi "/nonexistent/masc-music-launch.mid")
       (fun _ -> Ok ()));
  refused (Cmd.Score_view { sources = [ "\\title \"a\"" ]; index = 1 })
    ~cell_pixels:None

let test_music_lane_admission () =
  let module Wire = Masc_tui_protocol.Wire_music in
  let base_path = Filename.temp_dir "masc-music-lane" "" |> Unix.realpath in
  let masc_root = Common.masc_dir_from_base_path ~base_path in
  let revision = "test-revision" in
  let bundle = Filename.concat base_path revision in
  let executable = Filename.concat bundle "viewer.mjs" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
      Unix.mkdir masc_root 0o700; Unix.mkdir bundle 0o700;
      Out_channel.with_open_bin executable (fun _ -> ());
      let cap = match Wire.decode_capabilities
          (`Assoc ["protocol", `Int 1; "installed", `Bool true; "revision", `String revision;
                   "workspace", `Assoc ["base_path", `String base_path; "masc_root", `String masc_root];
                   "lanes", `List [`Assoc ["instance_id", `String "one"; "incarnation", `String "one"]]]) with
        | Ok cap -> cap | Error reason -> Alcotest.fail reason in
      let admits ?selected cap =
        Result.is_ok (Music_launch.lane_executable ~base_path ~executable ~selected cap) in
      Alcotest.(check bool) "slash opens authorized workspace" true (admits cap);
      Alcotest.(check bool) "selected exact incarnation" true (admits ~selected:"one" cap);
      Alcotest.(check bool) "reattached Lane" false (admits ~selected:"old" cap);
      Alcotest.(check bool) "stopped Lane" false (admits {cap with lanes = []});
      Alcotest.(check bool) "stale incarnation" false
        (admits ~selected:"one" {cap with lanes = ["one", "replacement"]});
      Alcotest.(check bool) "different workspace" false (admits {cap with masc_root = base_path});
      Alcotest.(check bool) "music programs of another revision" false (admits {cap with revision = Some "old"});
      Alcotest.(check bool) "a server without Studio" false (admits {cap with revision = None});
      let play_cmd =
        Cmd.Play_media
          {
            epoch = Epoch.initial;
            source = `Local "/tmp/a.mid";
            mime_type = Some "audio/midi";
            label = "a.mid";
          }
      in
      Alcotest.(check bool) "read session may play a MIDI attachment" true
        (Rbac_policy.is_cmd_allowed Rbac.worker_session play_cmd);
      Alcotest.(check bool) "read session cannot open the write-capable MIDI importer" false
        (Rbac_policy.is_cmd_allowed Rbac.worker_session
           (Cmd.Open_terminal_program (Cmd.Music_import_midi "/tmp/a.mid")));
      Alcotest.(check bool) "admin session may open the MIDI importer through Lane admission" true
        (Rbac_policy.is_cmd_allowed Rbac.admin_session
           (Cmd.Open_terminal_program (Cmd.Music_import_midi "/tmp/a.mid"))))

let test_music_launch_score_bundle () =
  let sources = [ "\\title \"newest\""; "\\title \"older\"" ] in
  let seen = ref None in
  let result =
    Music_launch.with_launch ~cell_pixels:(Some (9, 18))
      (Cmd.Score_view { sources; index = 2 })
      (fun launch ->
        match launch with
        | Music_launch.Score { bundle; index; cell_pixels } ->
            seen := Some bundle;
            Alcotest.(check int) "index reaches the viewer" 2 index;
            Alcotest.(check (pair int int)) "cell size reaches the viewer"
              (9, 18) cell_pixels;
            let json = Yojson.Safe.from_file bundle in
            Alcotest.(check (list string))
              "the bundle lists every source in order" sources
              (Yojson.Safe.Util.member "sources" json
              |> Yojson.Safe.Util.to_list
              |> List.map Yojson.Safe.Util.to_string);
            Ok ()
        | Music_launch.Workbench _ | Music_launch.Studio_file _ | Music_launch.Import_midi _ ->
            Error "a score request resolved to another program")
  in
  Alcotest.(check (result unit string)) "the launch succeeds" (Ok ()) result;
  (match !seen with
   | Some bundle ->
       Alcotest.(check bool) "the bundle is removed after the viewer exits"
         false (Sys.file_exists bundle)
   | None -> Alcotest.fail "the continuation never ran");
  let kept = ref None in
  let failed =
    Music_launch.with_launch ~cell_pixels:(Some (9, 18))
      (Cmd.Score_view { sources; index = 1 })
      (fun launch ->
        (match launch with
         | Music_launch.Score { bundle; _ } -> kept := Some bundle
         | Music_launch.Workbench _ | Music_launch.Studio_file _ | Music_launch.Import_midi _ -> ());
        Error "viewer failed")
  in
  Alcotest.(check (result unit string)) "the viewer's error comes back"
    (Error "viewer failed") failed;
  match !kept with
  | Some bundle ->
      Alcotest.(check bool) "the bundle is removed after a failure" false
        (Sys.file_exists bundle)
  | None -> Alcotest.fail "the continuation never ran"

(* Run [f] with this process's fd 2 pointed at a temp file. Returns what [f]
   returned and the text written to fd 2 meanwhile. *)
let with_stderr_in_file f =
  let path = Filename.temp_file "masc-music-launch-" ".stderr" in
  let saved = Unix.dup ~cloexec:true Unix.stderr in
  let capture = Unix.openfile path [ Unix.O_WRONLY; Unix.O_TRUNC ] 0o600 in
  Unix.dup2 capture Unix.stderr;
  Unix.close capture;
  let restore () =
    flush stderr;
    Unix.dup2 saved Unix.stderr;
    Unix.close saved
  in
  let result = Fun.protect ~finally:restore f in
  let text = In_channel.with_open_bin path In_channel.input_all in
  Sys.remove path;
  (result, text)

let test_music_launch_run () =
  let parent = Sys.getenv_opt "MASC_TUI_MUSIC_PALETTE" in
  let receipt = Filename.temp_file "masc-music-palette" ".json" in
  Fun.protect ~finally:(fun () -> Sys.remove receipt) (fun () ->
    let theme = Theme.of_preset Theme.Paper_light in
    let result = Music_launch.run ~theme:(theme, Masc_tui_term.Color.Truecolor) ~executable:"/bin/sh"
        ["-c"; {|printf '%s' "$MASC_TUI_MUSIC_PALETTE" > "$1"|}; "probe"; receipt] in
    Alcotest.(check (result unit string)) "palette reaches the interactive child" (Ok ()) result;
    let payload = Yojson.Safe.from_file receipt in
    let open Yojson.Safe.Util in
    Alcotest.(check int) "resolved surface" theme.surface_0 (member "surface" payload |> to_int);
    Alcotest.(check int) "selection ink" theme.selection_fg (member "selection_fg" payload |> to_int);
    Alcotest.(check int) "score page uses resolved paper" theme.surface_0
      (member "score" payload |> member "paper" |> to_int);
    Alcotest.(check (option string)) "handoff keeps the parent environment"
      parent (Sys.getenv_opt "MASC_TUI_MUSIC_PALETTE"));
  let sh script = Music_launch.run ~executable:"/bin/sh" [ "-c"; script ] in
  let result, logged =
    with_stderr_in_file (fun () ->
        sh "echo 'notice: edits kept at /tmp/x' >&2; exit 0")
  in
  Alcotest.(check (result unit string)) "a clean exit stays Ok" (Ok ()) result;
  Alcotest.(check string)
    "what the viewer wrote lands in this process's stderr"
    "masc-alphatex stderr:\nnotice: edits kept at /tmp/x\n" logged;
  let result, logged = with_stderr_in_file (fun () -> sh "exit 0") in
  Alcotest.(check (result unit string)) "a silent exit is Ok" (Ok ()) result;
  Alcotest.(check string) "a silent viewer leaves the log alone" "" logged;
  let result, logged =
    with_stderr_in_file (fun () ->
        sh "echo first >&2; echo 'bad midi' >&2; echo >&2; exit 3")
  in
  Alcotest.(check (result unit string))
    "the last non-blank stderr line ends the message"
    (Error "masc-alphatex exited with status 3: bad midi")
    result;
  Alcotest.(check string) "the whole text reaches the log too"
    "masc-alphatex stderr:\nfirst\nbad midi\n\n" logged;
  Alcotest.(check (result unit string)) "no stderr, no detail"
    (Error "masc-alphatex exited with status 4")
    (sh "exit 4");
  (match sh "kill -9 $$" with
   | Error detail ->
       Alcotest.(check bool) "a signal is named" true
         (String.starts_with ~prefix:"masc-alphatex ended on signal" detail)
   | Ok () -> Alcotest.fail "a killed viewer is an error");
  match Music_launch.run ~executable:"/nonexistent/masc-alphatex" [] with
  | Error _ -> ()
  | Ok () -> Alcotest.fail "a missing executable is an error"

(* The programs keep edits they could not save in the temporary folder, and
   play what they wrote there a moment ago. *)
let test_music_programs_write_where_no_keeper_does () =
  let private_dir =
    match Runtime_process_folder.private_dir () with
    | Ok dir -> dir
    | Error detail -> Alcotest.fail detail
  in
  let runs ?theme () =
    Music_launch.run ?theme ~executable:"/bin/sh"
      [ "-c"; {|test "$TMPDIR" = "$1"|}; "probe"; private_dir ]
  in
  Alcotest.(check (result unit string)) "a render" (Ok ()) (runs ());
  Alcotest.(check (result unit string)) "a screen" (Ok ())
    (runs ~theme:(Theme.of_preset Theme.Paper_light, Masc_tui_term.Color.Truecolor) ())

let suites =
  [ ( "music_launch"
    , [ Alcotest.test_case "viewer arguments and missing MIDI input" `Quick
            test_music_launch_args
      ; Alcotest.test_case "live Lane and local workspace admission" `Quick test_music_lane_admission
      ; Alcotest.test_case "score bundle lives only while the viewer runs" `Quick
            test_music_launch_score_bundle
      ; Alcotest.test_case "viewer exit, signal and stderr detail" `Quick
            test_music_launch_run
      ; Alcotest.test_case "the programs write where no Keeper does" `Quick
            test_music_programs_write_where_no_keeper_does
      ] )
  ]
