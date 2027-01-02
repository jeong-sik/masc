open Radio_clock_laws

type request = { served : int; world : world }

open Result.Syntax

(* Each type restates the model's own, so the compiler refuses this file
   when the Rocq model adds or drops a constructor, and the derived list
   holds every constructor. The name functions are total matches. *)

type regime = Radio_clock_laws.regime = RG_live | RG_held | RG_off [@@deriving enumerate]
type slot = Radio_clock_laws.slot = SL_hosted | SL_reading | SL_hostless [@@deriving enumerate]
type head = Radio_clock_laws.head = HD_none | HD_ready | HD_continues [@@deriving enumerate]

type panel = Radio_clock_laws.panel = PA_none | PA_waiting | PA_answer_ready | PA_pickup
[@@deriving enumerate]

type playing = Radio_clock_laws.playing =
  | PL_nothing
  | PL_ambience
  | PL_opening
  | PL_queue
  | PL_panel
  | PL_song
  | PL_timed
  | PL_news
  | PL_reading
  | PL_report
[@@deriving enumerate]

type action = Radio_clock_laws.action =
  | A_continue
  | A_stop
  | A_silence
  | A_ambience
  | A_opening
  | A_timed
  | A_queue
  | A_panel
  | A_report
  | A_song
  | A_news
  | A_read
[@@deriving enumerate]

let regime_name = function RG_live -> "live" | RG_held -> "held" | RG_off -> "off"

let slot_name = function
  | SL_hosted -> "hosted"
  | SL_reading -> "reading"
  | SL_hostless -> "hostless"

let head_name = function
  | HD_none -> "none"
  | HD_ready -> "ready"
  | HD_continues -> "continues"

let panel_name = function
  | PA_none -> "none"
  | PA_waiting -> "waiting"
  | PA_answer_ready -> "answer_ready"
  | PA_pickup -> "pickup"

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

let boundary_name = function
  | Day_end -> "day_end"
  | Slot_end -> "slot_end"
  | Timed_minute -> "timed_minute"
  | Answer_window -> "answer_window"

let request_json { served; world = w } : Yojson.Safe.t =
  let length = function None -> `Null | Some seconds -> `Int seconds in
  let occurrence = match w.w_occurrence with
    | None -> `Null
    | Some { oc_slot; oc_paid } -> `Assoc [ "slot", `Int oc_slot; "paid", `Bool oc_paid ] in
  let world = `Assoc [
    "regime", `String (regime_name w.w_regime); "occurrence", occurrence;
    "slot", `String (slot_name w.w_slot); "head", `String (head_name w.w_head);
    "turn", `Bool w.w_turn; "panel", `String (panel_name w.w_panel);
    "air", `String (playing_name w.w_air); "left", `Int w.w_left;
    "opening", length w.w_opening; "song", length w.w_song; "news", length w.w_news;
    "report", length w.w_report; "part", length w.w_part;
    "ambience", `Bool w.w_ambience; "listener", `Bool w.w_listener ] in
  `Assoc [ "served", `Int served; "world", world ]

let request_keys = [ "served"; "world" ]

let world_keys =
  [ "regime"; "occurrence"; "slot"; "head"; "turn"; "panel"; "air"; "left";
    "opening"; "song"; "news"; "report"; "part"; "ambience"; "listener" ]

let occurrence_keys = [ "slot"; "paid" ]
let song_keys = [ "now"; "served"; "intro"; "length"; "least"; "day"; "closing"; "booked" ]
let plan_keys = [ "ends_at"; "clip" ]

let greeting entries =
  let field (key, values) = key, `List (List.map (fun name -> `String name) values) in
  Yojson.Safe.to_string (`Assoc [ "names", `Assoc (List.map field entries) ])

let song_fields = [ "song", song_keys; "plan", plan_keys ]
let song_names_line = greeting song_fields

let names_line =
  greeting
    ([ "request", request_keys; "world", world_keys; "occurrence", occurrence_keys;
       "regime", List.map regime_name all_of_regime; "slot", List.map slot_name all_of_slot;
       "head", List.map head_name all_of_head; "panel", List.map panel_name all_of_panel;
       "air", List.map playing_name all_of_playing; "action", List.map action_name all_of_action ]
     @ song_fields)

(* A reason quotes what the line said with %S, which escapes every byte
   outside printable ASCII, so an answer is valid UTF-8 whatever came in. *)

(* An object holds no key outside [keys] and none twice. A key it lacks is
   found by [read]. *)
let fields what keys = function
  | `Assoc pairs ->
      (* Keys are from a closed schema. Stop at the first impossible
         member without copying and sorting every incoming name. *)
      let rec check = function
        | [] -> Ok pairs
        | (key, _) :: rest ->
            if not (List.exists (String.equal key) keys)
            then Error (Printf.sprintf "%s has an unknown key %S" what key)
            else if List.exists (fun (name, _) -> String.equal key name) rest
            then Error (Printf.sprintf "%s repeats a key" what)
            else check rest
      in
      check pairs
  | _ -> Error (what ^ " is not an object")

let read what key value pairs =
  match List.assoc_opt key pairs with
  | Some json -> value (what ^ "." ^ key) json
  | None -> Error (Printf.sprintf "%s has no %s" what key)

let natural label = function
  | `Int n when n >= 0 -> Ok n
  | `Int _ -> Error (label ^ " is negative")
  | `Intlit digits when String.starts_with ~prefix:"-" digits -> Error (label ^ " is negative")
  | `Intlit _ -> Error (label ^ " is too large")
  | _ -> Error (label ^ " is not a whole number")

let length label = function
  | `Null -> Ok None
  | json -> Result.map Option.some (natural label json)

let flag label = function `Bool b -> Ok b | _ -> Error (label ^ " is not true or false")

let named name all label = function
  | `String s -> (
      match List.find_opt (fun x -> name x = s) all with
      | Some x -> Ok x
      | None -> Error (Printf.sprintf "%s has no value %S" label s))
  | _ -> Error (label ^ " is not a string")

let occurrence label = function
  | `Null -> Ok None
  | json ->
      let* o = fields label occurrence_keys json in
      let* oc_slot = read label "slot" natural o in
      let* oc_paid = read label "paid" flag o in
      Ok (Some { oc_slot; oc_paid })

let world label json =
  let* w = fields label world_keys json in
  let* w_regime = read label "regime" (named regime_name all_of_regime) w in
  let* w_occurrence = read label "occurrence" occurrence w in
  let* w_slot = read label "slot" (named slot_name all_of_slot) w in
  let* w_head = read label "head" (named head_name all_of_head) w in
  let* w_turn = read label "turn" flag w in
  let* w_panel = read label "panel" (named panel_name all_of_panel) w in
  let* w_air = read label "air" (named playing_name all_of_playing) w in
  let* w_left = read label "left" natural w in
  let* w_opening = read label "opening" length w in
  let* w_song = read label "song" length w in
  let* w_news = read label "news" length w in
  let* w_report = read label "report" length w in
  let* w_part = read label "part" length w in
  let* w_ambience = read label "ambience" flag w in
  let* w_listener = read label "listener" flag w in
  Ok
    { w_regime; w_occurrence; w_slot; w_head; w_turn; w_panel; w_air; w_left;
      w_opening; w_song; w_news; w_report; w_part; w_ambience; w_listener }

type song = {
  now : int;
  served : int;
  intro : int;
  length : int;
  least : int;
  day : int;
  closing : int option;
  booked : int list;
}

type plan = { ends_at : int; clip : int option }

let minutes label = function
  | `List items ->
      List.fold_right
        (fun item rest ->
          let* rest = rest in
          let* minute = natural label item in
          Ok (minute :: rest))
        items (Ok [])
  | _ -> Error (label ^ " is not a list")

let song label json =
  let* s = fields label song_keys json in
  let* now = read label "now" natural s in
  let* served = read label "served" natural s in
  let* intro = read label "intro" natural s in
  let* song_length = read label "length" natural s in
  let* least = read label "least" natural s in
  let* day = read label "day" natural s in
  let* closing = read label "closing" length s in
  let* booked = read label "booked" minutes s in
  Ok { now; served; intro; length = song_length; least; day; closing; booked }

let plan { now; served; intro; length; least; day; closing; booked } =
  let after = booked_after now served in
  let next = List.find_opt (fun minute -> minute > after) (List.sort Int.compare booked) in
  let hard = deadline day closing None None in
  let cut = deadline day closing next None in
  { ends_at = song_end (now + intro) length least hard cut;
    clip = (if clip_goes_first now intro length least cut then Some cut.lim_at else None) }

module Input = struct
  type fields = (string * Yojson.Safe.t) list
  type 'a decoder = string -> Yojson.Safe.t -> ('a, string) result

  let request_keys = request_keys
  let fields = fields
  let read = read
  let flag = flag
  let action = named action_name all_of_action
  let playing = named playing_name all_of_playing

  let request label json =
    let* r = fields label request_keys json in
    let* served = read label "served" natural r in
    let* world = read label "world" world r in
    Ok { served; world }
end

let json_of_line line =
  (* Yojson's reason quotes the line and may cut a character in two. *)
  match Yojson.Safe.from_string line with
  | exception Yojson.Json_error _ -> Error "the line is not JSON"
  | json -> Ok json

let request_of_line line = Result.bind (json_of_line line) (Input.request "request")

type material_difference = {
  expected_material : Radio_clock_laws.material;
  observed_material : Radio_clock_laws.material;
}

let choice { served; world } = clock served world

let assess_with_material ({ served; world } as request) ~recorded ~observed ~evidence =
  let module S = Shadow_comparison_laws in
  let action =
    S.assess ( = ) (choice request) recorded observed
      (fun () -> explanations served world evidence observed recorded)
  in
  match action with
  | S.Matched ->
      let missing = material_mismatch served world evidence observed in
      let detail = Option.map (fun expected_material ->
        { expected_material; observed_material = evidence.started }) missing
      in
      S.validate_match missing action, detail
  | S.Drift _ | S.Explained _ | S.Unexplained -> action, None

let assess request ~recorded ~observed ~evidence =
  fst (assess_with_material request ~recorded ~observed ~evidence)

let plan_json { ends_at; clip } =
  let clip = match clip with Some minute -> `Int minute | None -> `Null in
  `Assoc [ ("ends_at", `Int ends_at); ("clip", clip) ]

let reply ~other line =
  let* json = json_of_line line in
  match json with
  | `Assoc [ ("song", asked) ] ->
      let* asked = song "song" asked in
      Ok ("plan", plan_json (plan asked))
  | json -> other json

let respond ~other line =
  Yojson.Safe.to_string
    (match reply ~other line with
     | Ok field -> `Assoc [ field ]
     | Error reason -> `Assoc [ ("error", `String reason) ])

let answer_song = respond ~other:(fun _ -> Error "Expected a song timing request")

let answer =
  respond ~other:(fun json ->
      let* request = Input.request "request" json in
      Ok ("action", `String (action_name (choice request))))
