let test () =
  let st = Tui_studio.init_default ~bpm:128 () in
  let st, _ = Tui_studio.step_key st Tui_studio.Key_tab in
  let st, _ = Tui_studio.step_key st (Tui_studio.Key_char 'i') in
  let st, eff1 = Tui_studio.step_key st (Tui_studio.Key_char '5') in
  let st, eff2 = Tui_studio.step_key st (Tui_studio.Key_char '7') in
  Alcotest.(check int) "live MIDI note trigger on fret 5" 1 (List.length eff1);
  Alcotest.(check int) "live MIDI note trigger on fret 7" 1 (List.length eff2);
  let st, _ = Tui_studio.step_key st Tui_studio.Key_esc in
  let st, _ = Tui_studio.step_key st (Tui_studio.Key_char ':') in
  let cmd_chars = [ 'c'; 'o'; 'm'; 'm'; 'i'; 't'; ' '; 't'; 'a'; 'k'; 'e'; '1' ] in
  let st =
    List.fold_left
      (fun acc c ->
        let next, _ = Tui_studio.step_key acc (Tui_studio.Key_char c) in
        next)
      st
      cmd_chars
  in
  let st, commit_effs = Tui_studio.step_key st Tui_studio.Key_enter in
  Alcotest.(check int)
    "committed_takes recorded"
    1
    (List.length st.committed_takes);
  let has_commit_eff =
    List.exists
      (function
        | Tui_studio.Eff_commit_take { take_id; alphatex } ->
            String.equal take_id "take1" && String.length alphatex > 0
        | Tui_studio.Eff_midi_trigger _
        | Tui_studio.Eff_midi_all_notes_off
        | Tui_studio.Eff_audition_alphatex _
        | Tui_studio.Eff_execute_command _
        | Tui_studio.Eff_status_toast _ ->
            false)
      commit_effs
  in
  Alcotest.(check bool) "emitted Eff_commit_take with alphaTex" true has_commit_eff;
  let run_colon st raw =
    let st, _ = Tui_studio.step_key st (Tui_studio.Key_char ':') in
    let st =
      String.fold_left
        (fun acc c -> fst (Tui_studio.step_key acc (Tui_studio.Key_char c)))
        st raw
    in
    Tui_studio.step_key st Tui_studio.Key_enter
  in
  let has_toast expected effs =
    List.exists
      (function
        | Tui_studio.Eff_status_toast msg -> String.equal msg expected
        | Tui_studio.Eff_midi_trigger _
        | Tui_studio.Eff_midi_all_notes_off
        | Tui_studio.Eff_audition_alphatex _
        | Tui_studio.Eff_commit_take _
        | Tui_studio.Eff_execute_command _ ->
            false)
      effs
  in
  let st, empty_effs = run_colon st "commit " in
  Alcotest.(check int)
    "empty :commit does not change committed_takes"
    1
    (List.length st.committed_takes);
  Alcotest.(check bool)
    "empty :commit emits usage toast"
    true
    (has_toast "Usage: :commit <take_id>" empty_effs);
  let st, bare_effs = run_colon st "commit" in
  Alcotest.(check int)
    "bare :commit does not change committed_takes"
    1
    (List.length st.committed_takes);
  Alcotest.(check bool)
    "bare :commit emits usage toast"
    true
    (has_toast "Usage: :commit <take_id>" bare_effs);
  let st, dup_effs = run_colon st "commit take1" in
  Alcotest.(check int)
    "duplicate :commit does not duplicate take1"
    1
    (List.length st.committed_takes);
  Alcotest.(check bool)
    "duplicate :commit emits duplicate toast"
    true
    (has_toast "Take already committed: take1" dup_effs);
  let ascii_lines = Tui_studio.render_ascii_tab st.tab_notes in
  Alcotest.(check int) "6 guitar tab strings rendered" 6 (List.length ascii_lines);
  let st, _ = Tui_studio.step_key st Tui_studio.Key_space in
  let _st, tick_effs = Tui_studio.advance_clock_tick st in
  Alcotest.(check bool)
    "step 0 triggers drum + guitar MIDI events"
    true
    (List.length tick_effs >= 2)

let () =
  Alcotest.run "tui_studio"
    [ "behavior", [ Alcotest.test_case "sequencer, MIDI effects and alphaTex take" `Quick test ] ]
