open Radio_clock_laws

type request = { served : int; world : world }

let ( let* ) = Result.bind

(* Each name function is a total match, so a constructor the Rocq model
   adds stops the build here. Each list is what the reader accepts and what
   [names_line] announces: a constructor left out of a list makes the
   worker's own list differ, and the worker refuses the program. *)

let regime_name = function RG_live -> "live" | RG_held -> "held" | RG_off -> "off"
let regimes = [ RG_live; RG_held; RG_off ]

let slot_name = function
  | SL_hosted -> "hosted"
  | SL_reading -> "reading"
  | SL_hostless -> "hostless"

let slots = [ SL_hosted; SL_reading; SL_hostless ]

let head_name = function
  | HD_none -> "none"
  | HD_ready -> "ready"
  | HD_continues -> "continues"

let heads = [ HD_none; HD_ready; HD_continues ]

let panel_name = function
  | PA_none -> "none"
  | PA_waiting -> "waiting"
  | PA_answer_ready -> "answer_ready"
  | PA_pickup -> "pickup"

let panels = [ PA_none; PA_waiting; PA_answer_ready; PA_pickup ]

let playing_name = function
  | PL_nothing -> "nothing"
  | PL_ambience -> "ambience"
  | PL_opening -> "opening"
  | PL_queue -> "queue"
  | PL_panel -> "panel"
  | PL_song -> "song"
  | PL_timed -> "timed"
  | PL_news -> "news"
  | PL_reading -> "reading"
  | PL_report -> "report"

let playings =
  [ PL_nothing; PL_ambience; PL_opening; PL_queue; PL_panel; PL_song; PL_timed;
    PL_news; PL_reading; PL_report ]

let action_name = function
  | A_continue -> "continue"
  | A_stop -> "stop"
  | A_silence -> "silence"
  | A_ambience -> "ambience"
  | A_opening -> "opening"
  | A_timed -> "timed"
  | A_queue -> "queue"
  | A_panel -> "panel"
  | A_report -> "report"
  | A_song -> "song"
  | A_news -> "news"
  | A_read -> "read"

let actions =
  [ A_continue; A_stop; A_silence; A_ambience; A_opening; A_timed; A_queue;
    A_panel; A_report; A_song; A_news; A_read ]

let request_keys = [ "served"; "world" ]

let world_keys =
  [ "regime"; "occurrence"; "slot"; "head"; "turn"; "panel"; "air"; "left";
    "opening"; "song"; "news"; "report"; "part"; "ambience"; "listener" ]

let occurrence_keys = [ "slot"; "paid" ]

let names_line =
  let strings xs = `List (List.map (fun x -> `String x) xs) in
  Yojson.Safe.to_string
    (`Assoc
      [ ( "names",
          `Assoc
            [ ("request", strings request_keys);
              ("world", strings world_keys);
              ("occurrence", strings occurrence_keys);
              ("regime", strings (List.map regime_name regimes));
              ("slot", strings (List.map slot_name slots));
              ("head", strings (List.map head_name heads));
              ("panel", strings (List.map panel_name panels));
              ("air", strings (List.map playing_name playings));
              ("action", strings (List.map action_name actions)) ] ) ])

(* An object holds no key outside [keys] and none twice. A key it lacks is
   found by [read]. *)
let fields what keys = function
  | `Assoc pairs -> (
      let named = List.map fst pairs in
      match List.find_opt (fun k -> not (List.mem k keys)) named with
      | Some k -> Error (Printf.sprintf "%s has an unknown key %s" what k)
      | None ->
          if List.length (List.sort_uniq String.compare named) = List.length named
          then Ok pairs
          else Error (Printf.sprintf "%s repeats a key" what))
  | _ -> Error (what ^ " is not an object")

let read key value pairs =
  match List.assoc_opt key pairs with
  | Some json -> value key json
  | None -> Error ("no " ^ key)

let natural key = function
  | `Int n when n >= 0 -> Ok n
  | `Int _ -> Error (key ^ " is negative")
  | `Intlit _ -> Error (key ^ " is too large")
  | _ -> Error (key ^ " is not a whole number")

let length key = function
  | `Null -> Ok None
  | json -> Result.map Option.some (natural key json)

let flag key = function `Bool b -> Ok b | _ -> Error (key ^ " is not true or false")

let named name all key = function
  | `String s -> (
      match List.find_opt (fun x -> name x = s) all with
      | Some x -> Ok x
      | None -> Error (Printf.sprintf "%s has no value %s" key s))
  | _ -> Error (key ^ " is not a string")

let occurrence key = function
  | `Null -> Ok None
  | json ->
      let* o = fields key occurrence_keys json in
      let* oc_slot = read "slot" natural o in
      let* oc_paid = read "paid" flag o in
      Ok (Some { oc_slot; oc_paid })

let world key json =
  let* w = fields key world_keys json in
  let* w_regime = read "regime" (named regime_name regimes) w in
  let* w_occurrence = read "occurrence" occurrence w in
  let* w_slot = read "slot" (named slot_name slots) w in
  let* w_head = read "head" (named head_name heads) w in
  let* w_turn = read "turn" flag w in
  let* w_panel = read "panel" (named panel_name panels) w in
  let* w_air = read "air" (named playing_name playings) w in
  let* w_left = read "left" natural w in
  let* w_opening = read "opening" length w in
  let* w_song = read "song" length w in
  let* w_news = read "news" length w in
  let* w_report = read "report" length w in
  let* w_part = read "part" length w in
  let* w_ambience = read "ambience" flag w in
  let* w_listener = read "listener" flag w in
  Ok
    { w_regime; w_occurrence; w_slot; w_head; w_turn; w_panel; w_air; w_left;
      w_opening; w_song; w_news; w_report; w_part; w_ambience; w_listener }

let request_of_line line =
  match Yojson.Safe.from_string line with
  | exception Yojson.Json_error reason -> Error ("not JSON: " ^ reason)
  | json ->
      let* r = fields "request" request_keys json in
      let* served = read "served" natural r in
      let* world = read "world" world r in
      Ok { served; world }

let answer line =
  Yojson.Safe.to_string
    (match request_of_line line with
     | Ok { served; world } -> `Assoc [ ("action", `String (action_name (clock served world))) ]
     | Error reason -> `Assoc [ ("error", `String reason) ])
