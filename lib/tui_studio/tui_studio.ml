type input_mode =
  | Mode_normal
  | Mode_command of string
  | Mode_perform

type focus_pane =
  | Pane_sequencer
  | Pane_guitar_tab
  | Pane_arrangement

type transport_state =
  | Stopped
  | Playing
  | Recording_take of { take_id : string }

type fret_note = {
  step_idx : int;
  string_idx : int;
  fret : int;
  duration_denom : int;
  velocity : int;
}

type phrase_track = {
  phrase_id : string;
  name : string;
  midi_channel : int;
  muted : bool;
  steps : bool array;
}

type region = {
  region_id : string;
  phrase_id : string;
  start_bar : int;
  length_bars : int;
}

type state = {
  mode : input_mode;
  focus : focus_pane;
  transport : transport_state;
  bpm : int;
  playhead_step : int;
  cursor_track : int;
  cursor_step : int;
  cursor_string : int;
  tracks : phrase_track list;
  arrangement : region list;
  tab_notes : fret_note list;
  committed_takes : string list;
}

type key_input =
  | Key_char of char
  | Key_esc
  | Key_enter
  | Key_space
  | Key_tab
  | Key_backspace
  | Key_left
  | Key_right
  | Key_up
  | Key_down

type studio_effect =
  | Eff_midi_trigger of {
      midi_channel : int;
      note : int;
      velocity : int;
    }
  | Eff_midi_all_notes_off
  | Eff_audition_alphatex of string
  | Eff_commit_take of {
      take_id : string;
      alphatex : string;
    }
  | Eff_execute_command of string
  | Eff_status_toast of string

(* Index 0 = string 1 (high E4 = MIDI 64) .. index 5 = string 6 (low E2 = MIDI 40). *)
let standard_guitar_midi_base = [| 64; 59; 55; 50; 45; 40 |]
let standard_guitar_labels = [| "e"; "B"; "G"; "D"; "A"; "E" |]

let clamp ~lo ~hi x = max lo (min hi x)

let init_default ?(bpm = 120) () =
  let bpm = clamp ~lo:20 ~hi:300 bpm in
  let kick = Array.make 16 false in
  kick.(0) <- true;
  kick.(4) <- true;
  kick.(8) <- true;
  kick.(12) <- true;
  let snare = Array.make 16 false in
  snare.(4) <- true;
  snare.(12) <- true;
  let bass = Array.make 16 false in
  bass.(0) <- true;
  bass.(3) <- true;
  bass.(7) <- true;
  bass.(10) <- true;
  let tracks =
    [
      {
        phrase_id = "phr-kick";
        name = "Kick";
        midi_channel = 10;
        muted = false;
        steps = kick;
      };
      {
        phrase_id = "phr-snare";
        name = "Snare";
        midi_channel = 10;
        muted = false;
        steps = snare;
      };
      {
        phrase_id = "phr-bass";
        name = "SubBass";
        midi_channel = 1;
        muted = false;
        steps = bass;
      };
    ]
  in
  let arrangement =
    [
      {
        region_id = "reg-intro";
        phrase_id = "phr-kick";
        start_bar = 1;
        length_bars = 4;
      };
      {
        region_id = "reg-groove";
        phrase_id = "phr-bass";
        start_bar = 5;
        length_bars = 8;
      };
    ]
  in
  {
    mode = Mode_normal;
    focus = Pane_sequencer;
    transport = Stopped;
    bpm;
    playhead_step = 0;
    cursor_track = 0;
    cursor_step = 0;
    cursor_string = 1;
    tracks;
    arrangement;
    tab_notes = [];
    committed_takes = [];
  }

let cycle_pane = function
  | Pane_sequencer -> Pane_guitar_tab
  | Pane_guitar_tab -> Pane_arrangement
  | Pane_arrangement -> Pane_sequencer

let render_alphatex ~bpm (notes : fret_note list) =
  let sorted =
    List.sort
      (fun a b ->
        let c = Int.compare a.step_idx b.step_idx in
        if c <> 0 then c else Int.compare a.string_idx b.string_idx)
      notes
  in
  let body =
    match sorted with
    | [] -> "r.1"
    | xs ->
        xs
        |> List.map (fun n ->
             Printf.sprintf "%d.%d.%d" n.fret n.string_idx n.duration_denom)
        |> String.concat " "
  in
  Printf.sprintf "\\tempo %d .\n%s |" bpm body

let render_ascii_tab ?(steps = 16) (notes : fret_note list) =
  let steps = clamp ~lo:4 ~hi:64 steps in
  let lines = Array.init 6 (fun _ -> Array.make steps "--") in
  List.iter
    (fun (n : fret_note) ->
      if
        n.step_idx >= 0
        && n.step_idx < steps
        && n.string_idx >= 1
        && n.string_idx <= 6
      then
        let cell =
          if n.fret < 10 then Printf.sprintf "-%d" n.fret
          else Printf.sprintf "%2d" n.fret
        in
        lines.(n.string_idx - 1).(n.step_idx) <- cell)
    notes;
  Array.to_list
    (Array.mapi
       (fun idx row ->
         Printf.sprintf
           "%s|%s|"
           standard_guitar_labels.(idx)
           (String.concat "-" (Array.to_list row)))
       lines)

let render_sequencer_grid (st : state) =
  List.mapi
    (fun t_idx (tr : phrase_track) ->
      let mute_flag = if tr.muted then "M" else " " in
      let cells =
        Array.to_list
          (Array.mapi
             (fun s_idx active ->
               let cursor_here =
                 st.focus = Pane_sequencer
                 && st.cursor_track = t_idx
                 && st.cursor_step = s_idx
               in
               let mark = if active then "#" else "." in
               if cursor_here then "[" ^ mark ^ "]" else " " ^ mark ^ " ")
             tr.steps)
      in
      Printf.sprintf "%-8s [%s] %s" tr.name mute_flag (String.concat "" cells))
    st.tracks

let toggle_sequencer_cell (st : state) =
  let tracks =
    List.mapi
      (fun idx (tr : phrase_track) ->
        if idx <> st.cursor_track then tr
        else
          let copy = Array.copy tr.steps in
          if st.cursor_step >= 0 && st.cursor_step < Array.length copy then
            copy.(st.cursor_step) <- not copy.(st.cursor_step);
          { tr with steps = copy })
      st.tracks
  in
  { st with tracks }

let toggle_track_mute (st : state) =
  let tracks =
    List.mapi
      (fun idx (tr : phrase_track) ->
        if idx <> st.cursor_track then tr else { tr with muted = not tr.muted })
      st.tracks
  in
  { st with tracks }

let upsert_fret_note (st : state) ~fret =
  let fret = clamp ~lo:0 ~hi:24 fret in
  let filtered =
    List.filter
      (fun (n : fret_note) ->
        not (n.step_idx = st.cursor_step && n.string_idx = st.cursor_string))
      st.tab_notes
  in
  let note_entry =
    {
      step_idx = st.cursor_step;
      string_idx = st.cursor_string;
      fret;
      duration_denom = 8;
      velocity = 100;
    }
  in
  let midi_pitch =
    standard_guitar_midi_base.(st.cursor_string - 1) + fret
  in
  ( { st with tab_notes = note_entry :: filtered },
    [
      Eff_midi_trigger
        { midi_channel = 2; note = midi_pitch; velocity = note_entry.velocity };
    ] )

let execute_colon_command (st : state) raw_cmd =
  let cmd = String.trim raw_cmd in
  let parts =
    String.split_on_char ' ' cmd
    |> List.filter (fun s -> String.length s > 0)
  in
  match parts with
  | [ "bpm"; n_str ] ->
      (match int_of_string_opt n_str with
       | Some n ->
           let bpm = clamp ~lo:20 ~hi:300 n in
           ( { st with mode = Mode_normal; bpm },
             [ Eff_status_toast (Printf.sprintf "Tempo set to %d BPM" bpm) ] )
       | None ->
           ( { st with mode = Mode_normal },
             [ Eff_status_toast "Invalid BPM integer" ] ))
  | [ "audition" ] ->
      let score = render_alphatex ~bpm:st.bpm st.tab_notes in
      ( { st with mode = Mode_normal },
        [ Eff_audition_alphatex score ] )
  | [ "commit" ] ->
      ( { st with mode = Mode_normal },
        [ Eff_status_toast "Usage: :commit <take_id>" ] )
  | [ "commit"; raw_take_id ] ->
      let take_id = String.trim raw_take_id in
      if String.equal take_id "" then
        ( { st with mode = Mode_normal },
          [ Eff_status_toast "Usage: :commit <take_id>" ] )
      else if List.exists (String.equal take_id) st.committed_takes then
        ( { st with mode = Mode_normal },
          [
            Eff_status_toast
              (Printf.sprintf "Take already committed: %s" take_id);
          ] )
      else
        let score = render_alphatex ~bpm:st.bpm st.tab_notes in
        ( {
            st with
            mode = Mode_normal;
            transport = Stopped;
            committed_takes = take_id :: st.committed_takes;
          },
          [ Eff_commit_take { take_id; alphatex = score } ] )
  | _ ->
      ( { st with mode = Mode_normal },
        [ Eff_execute_command cmd ] )

let move_horizontal (st : state) delta =
  { st with cursor_step = clamp ~lo:0 ~hi:15 (st.cursor_step + delta) }

let move_vertical (st : state) delta =
  match st.focus with
  | Pane_sequencer ->
      let hi = max 0 (List.length st.tracks - 1) in
      { st with cursor_track = clamp ~lo:0 ~hi (st.cursor_track + delta) }
  | Pane_guitar_tab ->
      {
        st with
        cursor_string = clamp ~lo:1 ~hi:6 (st.cursor_string + delta);
      }
  | Pane_arrangement -> st

let toggle_transport (st : state) =
  match st.transport with
  | Stopped ->
      ({ st with transport = Playing }, [ Eff_status_toast "Transport: PLAYING" ])
  | Playing | Recording_take _ ->
      ( { st with transport = Stopped },
        [ Eff_midi_all_notes_off; Eff_status_toast "Transport: STOPPED" ] )

let step_normal (st : state) = function
  | Key_tab -> ({ st with focus = cycle_pane st.focus }, [])
  | Key_space -> toggle_transport st
  | Key_left | Key_char 'h' -> (move_horizontal st (-1), [])
  | Key_right | Key_char 'l' -> (move_horizontal st 1, [])
  | Key_up | Key_char 'k' -> (move_vertical st (-1), [])
  | Key_down | Key_char 'j' -> (move_vertical st 1, [])
  | Key_char ':' -> ({ st with mode = Mode_command "" }, [])
  | Key_char 'i' ->
      ( { st with mode = Mode_perform },
        [ Eff_status_toast "Entered PERFORM mode (ESC to return)" ] )
  | Key_char 'm' -> (toggle_track_mute st, [])
  | Key_char 'r' ->
      let take_id =
        Printf.sprintf "take-%d" (List.length st.committed_takes + 1)
      in
      ( { st with transport = Recording_take { take_id } },
        [ Eff_status_toast ("Recording " ^ take_id) ] )
  | Key_char 'a' ->
      let score = render_alphatex ~bpm:st.bpm st.tab_notes in
      (st, [ Eff_audition_alphatex score ])
  | Key_enter | Key_char 'x' ->
      (match st.focus with
       | Pane_sequencer -> (toggle_sequencer_cell st, [])
       | Pane_guitar_tab | Pane_arrangement -> (st, []))
  | Key_char c when c >= '0' && c <= '9' && st.focus = Pane_guitar_tab ->
      upsert_fret_note st ~fret:(Char.code c - Char.code '0')
  | Key_esc | Key_backspace | Key_char _ -> (st, [])

let step_perform (st : state) = function
  | Key_esc -> ({ st with mode = Mode_normal }, [ Eff_midi_all_notes_off ])
  | Key_space -> toggle_transport st
  | Key_left -> (move_horizontal st (-1), [])
  | Key_right -> (move_horizontal st 1, [])
  | Key_up -> (move_vertical st (-1), [])
  | Key_down -> (move_vertical st 1, [])
  | Key_char c when c >= '0' && c <= '9' ->
      let st', effs = upsert_fret_note st ~fret:(Char.code c - Char.code '0') in
      (move_horizontal st' 1, effs)
  | Key_backspace ->
      let tab_notes =
        List.filter
          (fun (n : fret_note) ->
            not (n.step_idx = st.cursor_step && n.string_idx = st.cursor_string))
          st.tab_notes
      in
      ({ st with tab_notes }, [])
  | Key_tab -> ({ st with focus = cycle_pane st.focus }, [])
  | Key_enter -> (toggle_sequencer_cell st, [])
  | Key_char _ -> (st, [])

let step_command (st : state) buf = function
  | Key_esc -> ({ st with mode = Mode_normal }, [])
  | Key_enter -> execute_colon_command st buf
  | Key_backspace ->
      let len = String.length buf in
      let shortened = if len = 0 then "" else String.sub buf 0 (len - 1) in
      ({ st with mode = Mode_command shortened }, [])
  | Key_char c ->
      ({ st with mode = Mode_command (buf ^ String.make 1 c) }, [])
  | Key_space -> ({ st with mode = Mode_command (buf ^ " ") }, [])
  | Key_tab | Key_left | Key_right | Key_up | Key_down -> (st, [])

let step_key (st : state) key =
  match st.mode with
  | Mode_normal -> step_normal st key
  | Mode_perform -> step_perform st key
  | Mode_command buf -> step_command st buf key

let advance_clock_tick (st : state) =
  match st.transport with
  | Stopped -> (st, [])
  | Playing | Recording_take _ ->
      let step = st.playhead_step in
      let seq_triggers =
        List.filter_map
          (fun (tr : phrase_track) ->
            if not tr.muted && step < Array.length tr.steps && tr.steps.(step)
            then
              let base_note = if tr.midi_channel = 10 then 36 else 48 in
              Some
                (Eff_midi_trigger
                   {
                     midi_channel = tr.midi_channel;
                     note = base_note;
                     velocity = 110;
                   })
            else None)
          st.tracks
      in
      let tab_triggers =
        st.tab_notes
        |> List.filter (fun (n : fret_note) -> n.step_idx = step)
        |> List.map (fun (n : fret_note) ->
             let note =
               standard_guitar_midi_base.(n.string_idx - 1) + n.fret
             in
             Eff_midi_trigger
               { midi_channel = 2; note; velocity = n.velocity })
      in
      let next_step = (step + 1) mod 16 in
      ({ st with playhead_step = next_step }, seq_triggers @ tab_triggers)

let mode_to_yojson = function
  | Mode_normal -> `Assoc [ ("kind", `String "normal") ]
  | Mode_perform -> `Assoc [ ("kind", `String "perform") ]
  | Mode_command buf ->
      `Assoc [ ("kind", `String "command"); ("buffer", `String buf) ]

let focus_to_string = function
  | Pane_sequencer -> "sequencer"
  | Pane_guitar_tab -> "guitar_tab"
  | Pane_arrangement -> "arrangement"

let transport_to_yojson = function
  | Stopped -> `Assoc [ ("state", `String "stopped") ]
  | Playing -> `Assoc [ ("state", `String "playing") ]
  | Recording_take { take_id } ->
      `Assoc
        [ ("state", `String "recording_take"); ("take_id", `String take_id) ]

let track_to_yojson (tr : phrase_track) : Yojson.Safe.t =
  `Assoc
    [
      ("phrase_id", `String tr.phrase_id);
      ("name", `String tr.name);
      ("midi_channel", `Int tr.midi_channel);
      ("muted", `Bool tr.muted);
      ( "steps",
        `List (Array.to_list (Array.map (fun b -> `Bool b) tr.steps)) );
    ]

let region_to_yojson (r : region) : Yojson.Safe.t =
  `Assoc
    [
      ("region_id", `String r.region_id);
      ("phrase_id", `String r.phrase_id);
      ("start_bar", `Int r.start_bar);
      ("length_bars", `Int r.length_bars);
    ]

let note_to_yojson (n : fret_note) : Yojson.Safe.t =
  `Assoc
    [
      ("step_idx", `Int n.step_idx);
      ("string_idx", `Int n.string_idx);
      ("fret", `Int n.fret);
      ("duration_denom", `Int n.duration_denom);
      ("velocity", `Int n.velocity);
    ]

let state_to_yojson (st : state) : Yojson.Safe.t =
  `Assoc
    [
      ("mode", mode_to_yojson st.mode);
      ("focus", `String (focus_to_string st.focus));
      ("transport", transport_to_yojson st.transport);
      ("bpm", `Int st.bpm);
      ("playhead_step", `Int st.playhead_step);
      ("cursor_track", `Int st.cursor_track);
      ("cursor_step", `Int st.cursor_step);
      ("cursor_string", `Int st.cursor_string);
      ("tracks", `List (List.map track_to_yojson st.tracks));
      ("arrangement", `List (List.map region_to_yojson st.arrangement));
      ("tab_notes", `List (List.map note_to_yojson st.tab_notes));
      ( "committed_takes",
        `List (List.map (fun s -> `String s) st.committed_takes) );
    ]
