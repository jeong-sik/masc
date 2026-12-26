module Listen = Radio_heard_listen
module Programmes = Radio_heard_programmes
module Records = Radio_heard_records
module Wire = Radio_heard_wire

let longest_line = 1024 * 1024
let seconds_between_looks = 60.

type t = {
  tools : Listen.tools;
  settings : unit -> (Programmes.t, string) result;
  records : Records.t;
  mutable listening : bool;
}

let chosen settings programme = match settings with
  | Ok settings -> Programmes.chosen settings programme
  | Error (_ : string) -> true

(* One programme after another: a feed is some megabytes, and a recording more. *)
let listen t (settings : Programmes.t) =
  let chosen () = chosen (t.settings ()) in
  let hear (programme : Programmes.programme) =
    ( programme.id,
      if chosen () programme.id then
        Listen.podcast t.tools t.records ~chosen ~keep_hours:settings.keep_hours programme
      else Ok None ) in
  let found = List.map hear settings.programmes in
  let heard = List.filter_map (function _, Ok key -> key | _, Error _ -> None) found in
  let not_heard = List.filter_map (function id, Error why -> Some (id, why) | _, Ok _ -> None) found in
  Wire.Listened { heard; not_heard }

let begin_to_listen t ~sw ~say = match t.settings () with
  | Error reason -> say (Wire.Failed reason)
  | Ok _ when t.listening -> say (Wire.Failed "it is listening already")
  | Ok settings ->
    t.listening <- true;
    Eio.Fiber.fork_daemon ~sw (fun () ->
      let answer = listen t settings in
      t.listening <- false;
      say answer;
      `Stop_daemon)

let answer t ~sw ~say question =
  let now = t.tools.now () and chosen = chosen (t.settings ()) in
  let found into = Result.fold ~ok:into ~error:(fun reason -> Wire.Failed reason) in
  match question with
  | Wire.Listen -> begin_to_listen t ~sw ~say
  | Episodes { since } ->
    say (found (fun entries -> Wire.Noted entries) (Records.entries t.records ~now ~chosen ~since))
  | Words key -> say (found (fun words -> Wire.Words_were words) (Records.words t.records ~now ~chosen key))
  | Decide { key; by; verdict } -> say (Wire.Decided (Records.decide t.records ~now ~chosen key ~by verdict))

let rec look_for_old_words t clock =
  Eio.Time.sleep clock seconds_between_looks;
  match Records.tidy t.records ~now:(t.tools.now ()) ~chosen:(chosen (t.settings ())) with
  | Ok () -> look_for_old_words t clock
  | Error reason -> failwith ("old transcripts cannot be removed: " ^ reason)

let serve ~clock ~tools ~settings ~records ~input ~output =
  let t = { tools; settings; records; listening = false } in
  let whole_lines = Eio.Mutex.create () in
  let say id answer =
    Eio.Mutex.use_rw ~protect:false whole_lines (fun () ->
      Eio.Flow.copy_string (Wire.line ~id answer ^ "\n") output) in
  let lines = Eio.Buf_read.of_flow ~max_size:longest_line input in
  Eio.Switch.run (fun sw ->
    Eio.Fiber.fork_daemon ~sw (fun () -> look_for_old_words t clock);
    let rec next () = match Eio.Buf_read.line lines with
      | exception End_of_file -> ()
      | line ->
        let { Wire.id; question } = Wire.asked line in
        (match question with
         | Ok question -> answer t ~sw ~say:(say id) question
         | Error reason -> say id (Wire.Failed reason));
        next () in
    next ())
