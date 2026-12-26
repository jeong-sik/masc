(* The part of radio-store-driver that addons/tests/test_radio_player_in_ocaml.py
   asks. One request is an evening at the player. *)

module Player = Radio_outside.Player
module Track = Radio_station.Track

open Result.Syntax

let number value : Yojson.Safe.t = `Int value

(* An attempt has a random name, so it is told by how many there were before it. *)
let numbered seen attempt =
  if not (List.mem attempt !seen) then seen := !seen @ [ attempt ];
  number (Option.get (List.find_index (String.equal attempt) !seen))

let patience = 10.

let evening env player steps =
  let clock = Eio.Stdenv.clock env in
  let rec found look = match look () with
    | Some it -> it
    | None -> Eio.Time.sleep clock 0.01; found look in
  let await look =
    Result.map_error (fun `Timeout -> "it did not happen")
      (Eio.Time.with_timeout clock patience (fun () -> Ok (found look))) in
  let seen = ref [] in
  let ended () = Option.fold ~none:`Null ~some:(numbered seen) (Player.ended player) in
  let play key song again : Yojson.Safe.t =
    match Result.bind (Track.of_string song) (Player.play player ~key ~again) with
    | Ok { attempt; goes_on } -> `List [ numbered seen attempt; `Bool goes_on ]
    | Error _ -> `String "refused" in
  (* The child acknowledges TERM, so cancellation cannot win before the
     station has actually begun to stop it. *)
  let cancel_on_term marker request =
    Eio.Fiber.first request (fun () ->
      let+ () = await (fun () -> if Sys.file_exists marker then Some () else None) in
      `String "cancelled") in
  let step : Yojson.Safe.t -> (Yojson.Safe.t, string) result = function
    | `List [ `String "play"; `String key; `String song; `Bool again ] -> Ok (play key song again)
    | `List [ `String "play and look"; `String key; `String song ] ->
      let played, looked = Eio.Fiber.pair (fun () -> play key song false) ended in
      Ok (`List [ played; looked ])
    | `List [ `String "cancel replacement"; `String key; `String song; `String marker ] ->
      cancel_on_term marker (fun () -> Ok (play key song false))
    | `List [ `String "cancel stop"; `String marker ] ->
      cancel_on_term marker (fun () -> Result.map (fun () -> `Null) (Player.stop player))
    | `List [ `String "stop" ] -> Result.map (fun () -> `Null) (Player.stop player)
    | `List [ `String "ended" ] -> Ok (ended ())
    | `List [ `String "at the end" ] -> Result.map (numbered seen) (await (fun () -> Player.ended player))
    | `List [ `String "rename"; `String from; `String into ] -> Sys.rename from into; Ok `Null
    | `List [ `String "it runs"; `String sign ] ->
      let+ () = await (fun () -> if Sys.file_exists sign then Some () else None) in
      Sys.remove sign;
      `Null
    | _ -> Error "no such step" in
  Masc_result_list.map step steps

let act ~folder ~name steps =
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      let* player = Player.create env ~sw ~folder ~name in
      Result.map (fun answers -> `List answers) (evening env player steps)))
