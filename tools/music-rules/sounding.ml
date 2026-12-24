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

let rec moment player heard =
  let state = ref heard in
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
      ("hear", method4 hear);
      ("takeUp", method1 take_up);
      ("copy", method0 (fun () -> moment player !state));
    |]

(* A page has a sound for each font that it read. *)
let most_sounds = 1 lsl 16

let read t bytes =
  let bytes = Jsoo_runtime.Typed_array.Bigstring.of_uint8Array bytes in
  let size = Bigarray.Array1.dim bytes in
  let byte i =
    if i < size then Some (Char.code (Bigarray.Array1.get bytes i)) else None
  in
  match Sounder.read byte size with
  | Error why -> refuse why
  | Ok font ->
      let prepare sound bank program =
        Sounder.prepare t font
          (whole ~most:most_sounds "sound" sound)
          (whole ~most:most_bank "bank" bank)
          (whole ~most:most_data "program" program)
        |> List.map (fun step -> method0 (fun () -> numbers (step ())))
        |> Array.of_list |> Js.array
      in
      Js.obj
        [|
          ("soundAt", number font.sound_at);
          ("soundSize", number font.sound_size);
          ("prepare", method3 prepare);
        |]

let not_prepared bank program =
  let words = Printf.sprintf "bank %d, program %d is not prepared" bank program in
  throw (Js.new_obj (Js.pure_js_expr "Error") [| Js.string words |])

let player rate =
  match whole ~most:(Sounder.Stages.most_rate - 1) "rate" rate with
  | exception Not_a_number name -> not_a_number name
  | 0 -> not_a_number "rate"
  | rate ->
      let t = Sounder.make rate in
      let hear port status first second =
        match message (Sounder.hear t) port status first second with
        | orders -> numbers orders
        | exception Sounder.Not_prepared (bank, program) ->
            not_prepared bank program
      in
      let pass frames =
        numbers (Sounder.pass t (whole ~most:most_frames "frames" frames))
      in
      Js.obj
        [|
          ("read", method1 (read t));
          ("hear", method4 hear);
          ("pass", method1 pass);
          ("stop", method0 (fun () -> numbers (Sounder.stop t)));
          ("release", method0 (fun () -> numbers (Sounder.release t)));
          ("moment", method0 (fun () -> moment t Sounder.Notes.silence));
        |]

(* Which instruments the messages of a song ask for, each as bank and program. *)
let uses () =
  let seen = Hashtbl.create 16 and state = ref Sounder.Notes.silence in
  let hear port status first second =
    state := message (Sounder.uses seen !state) port status first second
  in
  let list () =
    Hashtbl.fold (fun asked () all -> asked :: all) seen []
    |> List.sort compare
    |> List.map (fun (bank, program) -> numbers [ bank; program ])
    |> Array.of_list |> Js.array
  in
  Js.obj [| ("hear", method4 hear); ("list", method0 list) |]
