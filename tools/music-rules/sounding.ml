(* The page's door to the rules for a font and its notes. Every answer is a list
   of orders for the arithmetic, as sounder.ml writes them. *)

open Door

let numbers words = Js.array (Array.of_list (List.map number words))

(* What a MIDI message can say. *)
let most_port = 255
let most_status = 255
let most_data = 127
let most_bank = 128

(* One call lets this many frames pass at most. *)
let most_frames = 1 lsl 20

let message hear port status first second =
  hear
    (whole ~most:most_port "port" port)
    (whole ~most:most_status "status" status)
    (whole ~most:most_data "first" first)
    (whole ~most:most_data "second" second)

let moment player =
  let state = ref Sounder.Notes.silence in
  let hear port status first second =
    state := message (Sounder.hear_silently !state) port status first second
  in
  let take_up sounding =
    let moment =
      if Js.to_bool sounding then !state else Sounder.Notes.without_notes !state
    in
    numbers (Sounder.take_up player moment)
  in
  Js.obj
    [|
      ("hear", Js.callback_with_arity 4 hear);
      ("takeUp", Js.callback_with_arity 1 take_up);
    |]

let player font rate =
  match whole ~most:(Sounder.Stages.most_rate - 1) "rate" rate with
  | exception Not_a_number name -> not_a_number name
  | rate ->
      let t = Sounder.make font rate in
      let prepare bank program =
        numbers
          (Sounder.prepare t
             (whole ~most:most_bank "bank" bank)
             (whole ~most:most_data "program" program))
      in
      let hear port status first second =
        numbers (message (Sounder.hear t) port status first second)
      in
      let pass frames =
        numbers (Sounder.pass t (whole ~most:most_frames "frames" frames))
      in
      Js.obj
        [|
          ("prepare", Js.callback_with_arity 2 prepare);
          ("hear", Js.callback_with_arity 4 hear);
          ("pass", Js.callback_with_arity 1 pass);
          ("stop", Js.callback_with_arity 1 (fun () -> numbers (Sounder.stop t)));
          ("moment", Js.callback_with_arity 1 (fun () -> moment t));
        |]

let read bytes =
  let bytes = Jsoo_runtime.Typed_array.Bigstring.of_uint8Array bytes in
  let size = Bigarray.Array1.dim bytes in
  let byte i =
    if i < size then Some (Char.code (Bigarray.Array1.get bytes i)) else None
  in
  match Sounder.read byte size with
  | Error why -> refuse why
  | Ok font ->
      Js.obj
        [|
          ("soundAt", number font.sound_at);
          ("soundSize", number font.sound_size);
          ("player", Js.callback_with_arity 1 (player font));
        |]
