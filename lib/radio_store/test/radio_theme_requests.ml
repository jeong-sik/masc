(* The part of radio-store-driver that addons/tests/test_radio_themes_in_ocaml.py
   asks. The station's recordings are those of the last ["themes"] request. *)

module Themes = Radio_sounds.Themes
module Voice = Radio_sounds.Voice

open Result.Syntax

let station = ref None
let themes () = Option.to_result ~none:"there is no station" !station

let programme : Yojson.Safe.t -> (Themes.programme option, string) result = function
  | `Null -> Ok None
  | `List [ `Int hour; `String title ] -> Ok (Some { hour; title })
  | _ -> Error "not a programme"

let file : Yojson.Safe.t -> Voice.t option = function
  | `String name -> Voice.of_string name
  | _ -> None

let cue (cue : Themes.cue) : Yojson.Safe.t =
  `List
    [ `String cue.channel; `String cue.title; `String (cue.file :> string); `String cue.sha256; `Float cue.seconds;
      Themes.on_air cue ]

let found = Option.fold ~none:`Null ~some:cue

let act db : Yojson.Safe.t -> (Yojson.Safe.t, string) result = function
  | `List [ `String "themes"; `String manifest; `String folder ] ->
    station := Some (Themes.create ~manifest ~folder);
    Ok `Null
  | `List [ `String "refresh themes" ] ->
    let* themes = themes () in
    let+ () = Themes.refresh themes in
    `List (List.map cue (Themes.cues themes))
  | `List [ `String "announcing"; `String channel; asked ] ->
    let* themes = themes () in
    let+ programme = programme asked in
    `List [ found (Themes.announcing themes ~channel programme); Themes.status themes ~channel programme ]
  | `List [ `String "background"; `String channel; last ] ->
    let+ themes = themes () in
    found (Themes.background themes ~channel ~last:(file last))
  | `List [ `String "leaves"; name; `Float started; `Float stops; `Float now ] ->
    let+ themes = themes () in
    `Float (Themes.leaves themes (file name) ~started ~stops ~now)
  | request -> Radio_bulletin_requests.act db request
