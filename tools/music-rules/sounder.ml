(* Puts the proved rules for a font, its notes and their stages together, and
   writes what they decide as whole numbers for the arithmetic. It decides
   nothing itself. *)

module Font = Soundfont_reading_laws
module Notes = Music_notes_laws
module Stages = Music_stages_laws

(* Which recordings an instrument has is found before the music that uses it
   plays. Instruments can come from several fonts. The numbers of their
   recordings go on from one to the next. *)
type t = {
  rate : int;
  presets : (int * int, (int * Font.recording) list) Hashtbl.t;
  recordings : (int, Font.recording) Hashtbl.t;
  mutable state : Notes.state;
}

let make rate =
  {
    rate;
    presets = Hashtbl.create 16;
    recordings = Hashtbl.create 256;
    state = Notes.silence;
  }

(* Where the eight settings of an envelope begin (SoundFont 2.04, 8.1.2). *)
let tone_settings = 25
let volume_settings = 33

let shape (r : Font.recording) at =
  match List.filteri (fun i _ -> i >= at && i < at + 8) r.values with
  | [ delay; attack; hold; decay; loses; release; hold_by_key; decay_by_key ] ->
      { Stages.delay; attack; hold; decay; loses; release; hold_by_key; decay_by_key }
  | _ -> invalid_arg "a recording has all of its settings"

let volume t key r = Stages.volume_lengths t.rate key (shape r volume_settings)
let tone t key r = Stages.lengths_of t.rate key (shape r tone_settings)

(* ---- The orders as whole numbers ----

   Each is its kind, how many numbers follow, and those numbers. *)

let order kind words = kind :: List.length words :: words

let learn sound (which, (r : Font.recording)) =
  let way, turn_from, turn_at =
    match r.around with
    | Font.Never -> (0, 0, 0)
    | Always (a, b) -> (1, a, b)
    | While_held (a, b) -> (2, a, b)
  in
  let mover (m : Font.mover) =
    [ m.source; m.target; m.amount; m.scaled_by; m.transform ]
  in
  order 1
    ([ which; sound; r.first; r.last; way; turn_from; turn_at; r.rate; r.root_key; r.root_tuning ]
    @ r.values
    @ List.concat_map mover r.moves)

let channels_of_a_port = 16
let line (port, channel) = (port * channels_of_a_port) + channel

(* A coarse and a fine half of seven bits each. *)
let halves (coarse, fine) = (coarse * 128) + fine

let moves l (c : Notes.channel) =
  order 2
    ([
       line l;
       c.pressure;
       halves c.wheel;
       fst c.reach;
       snd c.reach;
       halves c.fine;
       c.coarse;
     ]
    @ List.concat_map (fun (which, value) -> [ which; value ]) c.controls)

let lengths (l : Stages.lengths) =
  [ l.waits; l.rises; l.holds; l.falls; l.lost; l.sinks; l.fades ]

let words t = function
  | Notes.Moves (l, c) -> moves l c
  | Begin (n, l, struck, key, velocity, which) ->
      let r = Hashtbl.find t.recordings which in
      order 3
        ([ n; line l; struck; key; velocity; which ]
        @ lengths (volume t key r)
        @ lengths (tone t key r))
  | Let_go n -> order 4 [ n ]
  | Cut_off n -> order 5 [ n; Stages.cut_blocks t.rate ]
  | End n -> order 6 [ n ]

(* ---- What is asked ---- *)

(* The recordings of a preset, each on its own. One comes from a zone of the
   preset and a zone of the instrument there, so a font with only these two has
   only that one. *)
let one_by_one (font : Font.font) (preset : Font.preset) =
  List.concat_map
    (fun (which, zone) ->
      match List.nth_opt font.instruments which with
      | None -> []
      | Some instrument ->
          let parts = { preset.parts with single = [ (0, zone) ] } in
          List.map
            (fun recording ->
              let instruments = [ { instrument with Font.single = [ recording ] } ] in
              fun () -> Font.recordings { font with instruments } { preset with parts })
            instrument.single)
    preset.parts.single

(* From now on [font] gives the instrument. The arithmetic has the samples of the
   font as [sound]. Each step gives the orders that teach a recording. They are
   many, and an audio thread has no time for all of them at once. The instrument
   is there after the last step. *)
let prepare t font sound bank program =
  let found = ref [] in
  let teach find () =
    let learned = Font.numbered (Hashtbl.length t.recordings) (find ()) in
    List.iter (fun (which, r) -> Hashtbl.replace t.recordings which r) learned;
    found := List.rev_append learned !found;
    List.concat_map (learn sound) learned
  in
  let finish () =
    Hashtbl.replace t.presets (bank, program) (List.rev !found);
    []
  in
  let all =
    match Font.preset_for font bank program with
    | None -> []
    | Some preset -> List.map teach (one_by_one font preset)
  in
  all @ [ finish ]

(* A song asked for an instrument that nobody prepared: its bank and program. *)
exception Not_prepared of int * int

let hear t port status first second =
  let takes bank program key velocity =
    let known =
      match Hashtbl.find_opt t.presets (bank, program) with
      | Some known -> known
      | None -> raise (Not_prepared (bank, program))
    in
    List.map
      (fun (which, (r : Font.recording)) ->
        {
          Notes.which;
          its_class = r.ending;
          its_fades = (volume t key r).fades * Stages.block;
        })
      (Font.struck known key velocity)
  in
  let instruments =
    { Notes.takes; cut_fades = Stages.cut_blocks t.rate * Stages.block }
  in
  let orders, state =
    Notes.hear instruments
      (port, status mod channels_of_a_port)
      (Notes.read (status / channels_of_a_port) first second)
      t.state
  in
  t.state <- state;
  List.concat_map (words t) orders

let told t (orders, state) =
  t.state <- state;
  List.concat_map (words t) orders

let pass t frames = told t (Notes.pass frames t.state)
let stop t = told t (Notes.stop_all t.state)

(* Another moment of the song: what was heard before it, without a sound. *)
let hear_silently state port status first second =
  Notes.hear_silently
    (port, status mod channels_of_a_port)
    (Notes.read (status / channels_of_a_port) first second)
    state

let take_up t moment = told t (Notes.take_up moment t.state)

(* All keys are let go, and nothing else changes: the end of a song. *)
let release t = take_up t (Notes.without_notes t.state)

(* The instruments that a song asks for, whatever a font has. No note is kept:
   which instrument the next one asks for does not depend on them. *)
let uses seen state port status first second =
  let takes bank program _ _ =
    Hashtbl.replace seen (bank, program) ();
    []
  in
  let _, state =
    Notes.hear
      { Notes.takes; cut_fades = 0 }
      (port, status mod channels_of_a_port)
      (Notes.read (status / channels_of_a_port) first second)
      state
  in
  Notes.without_notes state

(* ---- Fonts ---- *)

let table = function
  | Font.Sdta -> "sdta"
  | Pdta -> "pdta"
  | Smpl -> "smpl"
  | Shdr -> "shdr"
  | Inst -> "inst"
  | Ibag -> "ibag"
  | Igen -> "igen"
  | Imod -> "imod"
  | Phdr -> "phdr"
  | Pbag -> "pbag"
  | Pgen -> "pgen"
  | Pmod -> "pmod"

let reason = function
  | Font.Not_a_font -> "not a SoundFont file"
  | Too_large -> "too large"
  | Cut_short -> "cut short"
  | Lacks t -> "lacks " ^ table t
  | Breaks t -> "broken " ^ table t
  | Compressed -> "compressed"

let read byte size =
  match Font.read byte size with
  | Font.Takes font -> Ok font
  | Refuses why -> Error (reason why)
