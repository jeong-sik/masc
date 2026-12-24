open Trpg_json
module Event = Trpg_event

let ( let* ) = Result.bind

(* How many digits a number of a proposal's name has at most. *)
let digits = 9

let proposal value label =
  let* written = text value label in
  let counted part =
    let decimal = String.for_all (function '0' .. '9' -> true | _ -> false) part in
    if decimal && String.length part <= digits && not (String.starts_with ~prefix:"0" part)
    then int_of_string_opt part else None in
  let of_parts = function
    | [ campaign; place ] ->
      (match counted campaign, counted place with
       | Some for_campaign, Some place -> Some { Trpg_scene_laws.for_campaign; place }
       | Some _, None | None, (Some _ | None) -> None)
    | [] | [ _ ] | _ :: _ :: _ :: _ -> None in
  match of_parts (String.split_on_char '-' written) with
  | Some proposal -> Ok proposal
  | None -> refuse "%s is a campaign's number and a proposal's place, such as 4-2, each of %d digits at most" label digits

let abilities value label =
  let* scores = obj value label in
  Masc_result_list.map (fun (id, score) ->
      let* score = integer score (label ^ "." ^ id) in
      Ok (id, score)) scores

let choice label value =
  let* get = exact value [ "text"; "ability"; "dc"; "gain"; "hp_delta"; "danger"; "item" ] label in
  let at field = label ^ "." ^ field in
  let* said = text (get "text") (at "text") in
  let* ability = text (get "ability") (at "ability") in
  let* difficulty = integer (get "dc") (at "dc") in
  let* gain = integer (get "gain") (at "gain") in
  let* hp_delta = integer (get "hp_delta") (at "hp_delta") in
  let* danger = integer (get "danger") (at "danger") in
  let* item = match get "item" with
    | `Null -> Ok None
    | (`Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `String _) as item ->
      Result.map Option.some (text item (at "item")) in
  Ok { Event.text = said; ability; difficulty; gain; hp_delta; danger; item }

let roll value label =
  let* get = exact value [ "dice"; "modifier"; "dc" ] label in
  let* dice = each (get "dice") (label ^ ".dice") (fun label die -> integer die label) in
  let* modifier = integer (get "modifier") (label ^ ".modifier") in
  let* against = integer (get "dc") (label ^ ".dc") in
  Ok { Event.dice; modifier; against }

type kind_taken = It_chose | It_held_back

let taken value label =
  let* fields = obj value label in
  let kind = Option.value (List.assoc_opt "kind" fields) ~default:`Null in
  let* kind = named [ "chose", It_chose; "held_back", It_held_back ] kind (label ^ ".kind") in
  match kind with
  | It_chose ->
    let* get = exact value [ "kind"; "option"; "roll" ] label in
    let* choice = whole (get "option") (label ^ ".option") in
    let* roll = roll (get "roll") (label ^ ".roll") in
    Ok (Event.Chose { choice; roll })
  | It_held_back -> let* _ = exact value [ "kind" ] label in Ok Event.Held_back

let character label value =
  let* get = exact value [ "seat"; "name"; "operator"; "abilities"; "hp"; "items" ] label in
  let at field = label ^ "." ^ field in
  let* seat = text (get "seat") (at "seat") in
  let* name = text (get "name") (at "name") in
  let* operator = boolean (get "operator") (at "operator") in
  let* abilities = abilities (get "abilities") (at "abilities") in
  let* hp = integer (get "hp") (at "hp") in
  let* items = each (get "items") (at "items") (fun label item -> text item label) in
  Ok { Event.seat; name; operator; abilities; hp; items }

(* A campaign's own ruleset is read by the rules of a package file: a log
   cannot hold one that the package would refuse. *)
let ruleset value label =
  let* get = exact value [ "name"; "file" ] label in
  let* name = text (get "name") (label ^ ".name") in
  let* ruleset = Trpg_ruleset.of_json name (get "file") in
  let* package = Trpg_package.here in
  let* () = Trpg_package.covered package.bounds ruleset in
  Ok ruleset

let theme value label =
  let* package = Trpg_package.here in
  named (List.map (fun theme -> theme, theme) package.themes) value label

type kind =
  | Campaign_opened | Design_applied | Pictures_chosen | Narration_requested | Scene_narrated | Epilogue
  | Narration_refused | Decision_asked | Decision_answered | Decision_written | Declared | Operator_asked
  | Operator_answered | Round_closed | Seat_joined | Follows_set | Ended | Picture_requested | Picture_drawn
  | Picture_refused

let kinds = [
  "campaign_opened", Campaign_opened; "design_applied", Design_applied; "pictures_chosen", Pictures_chosen;
  "narration_requested", Narration_requested; "scene_narrated", Scene_narrated; "epilogue", Epilogue;
  "narration_refused", Narration_refused; "decision_asked", Decision_asked; "decision_answered", Decision_answered;
  "decision_written", Decision_written; "declared", Declared; "operator_asked", Operator_asked;
  "operator_answered", Operator_answered; "round_closed", Round_closed; "seat_joined", Seat_joined;
  "then_set", Follows_set; "ended", Ended; "picture_requested", Picture_requested; "picture_drawn", Picture_drawn;
  "picture_refused", Picture_refused;
]

let of_json value label =
  let* fields = obj value label in
  let kind = Option.value (List.assoc_opt "kind" fields) ~default:`Null in
  let* kind = named kinds kind (label ^ ".kind") in
  let within name = label ^ "." ^ name in
  let holding names = exact value ("kind" :: names) label in
  let said get name = text (get name) (within name) in
  let round get = whole (get "round_no") (within "round_no") in
  let time get = real (get "at") (within "at") in
  let answered get =
    let* ask_id = said get "ask_id" in
    let* responder = obj (get "responder") (within "responder") in
    let* at = real (get "answered_at") (within "answered_at") in
    Ok (ask_id, responder, at) in
  let follows get = Trpg_ending.next_of_json (get "then") (within "then") in
  let picture get =
    let* request_id = said get "request_id" in
    let* of_round = round get in
    let* at = time get in
    Ok ({ Event.request_id; of_round }, at) in
  match kind with
  | Campaign_opened ->
    let* get = holding [ "campaign_id"; "premise"; "goal"; "then"; "language"; "seed"; "ruleset"; "theme";
                         "characters"; "at" ] in
    let* campaign_id = said get "campaign_id" in
    let* premise = said get "premise" in
    let* goal = said get "goal" in
    let* follows = follows get in
    let* language = said get "language" in
    let* seed = integer (get "seed") (within "seed") in
    let* ruleset = ruleset (get "ruleset") (within "ruleset") in
    let* theme = theme (get "theme") (within "theme") in
    let* party = each (get "characters") (within "characters") character in
    let* at = time get in
    Ok (Event.Campaign_opened { campaign_id; premise; goal; follows; language; seed; ruleset; theme; party; at })
  | Design_applied ->
    let* get = holding [ "proposal" ] in
    let* proposal = proposal (get "proposal") (within "proposal") in
    Ok (Event.Design_applied proposal)
  | Pictures_chosen -> let* _ = holding [] in Ok Event.Pictures_chosen
  | Narration_requested ->
    let* get = holding [ "request_id"; "round_no"; "at" ] in
    let* request_id = said get "request_id" in
    let* round = round get in
    let* at = time get in
    Ok (Event.Narration_requested { request_id; round; at })
  | Scene_narrated ->
    let* get = holding [ "round_no"; "narration"; "situation"; "options"; "at" ] in
    let* round = round get in
    let* narration = said get "narration" in
    let* situation = said get "situation" in
    let* choices = each (get "options") (within "options") choice in
    let* at = time get in
    Ok (Event.Scene_narrated { round; narration; situation; choices; at })
  | Epilogue ->
    let* get = holding [ "round_no"; "narration"; "epilogue"; "at" ] in
    let* of_round = round get in
    let* narration = said get "narration" in
    let* epilogue = said get "epilogue" in
    let* at = time get in
    Ok (Event.Epilogue { of_round; narration; epilogue; at })
  | Narration_refused ->
    let* get = holding [ "request_id"; "round_no"; "reason"; "at" ] in
    let* request_id = said get "request_id" in
    let* round = round get in
    let* reason = said get "reason" in
    let* at = time get in
    Ok (Event.Narration_refused { request_id; round; reason; at })
  | Decision_asked ->
    let* get = holding [ "ask_id"; "request_id"; "at" ] in
    let* ask_id = said get "ask_id" in
    let* request_id = said get "request_id" in
    let* at = time get in
    Ok (Event.Decision_asked { ask_id; request_id; at })
  | Decision_answered ->
    let* get = holding [ "ask_id"; "retry"; "responder"; "answered_at" ] in
    let* ask_id, responder, at = answered get in
    let* retry = boolean (get "retry") (within "retry") in
    Ok (Event.Decision_answered { ask_id; retry; responder; at })
  | Decision_written ->
    let* get = holding [ "ask_id"; "words"; "responder"; "answered_at" ] in
    let* ask_id, responder, at = answered get in
    let* words = said get "words" in
    Ok (Event.Decision_written { ask_id; words; responder; at })
  | Declared ->
    let* get = holding [ "round_no"; "seat"; "intent"; "taken"; "at" ] in
    let* in_round = round get in
    let* seat = said get "seat" in
    let* intent = said get "intent" in
    let* taken = taken (get "taken") (within "taken") in
    let* at = time get in
    Ok (Event.Declared { in_round; seat; intent; taken; at })
  | Operator_asked ->
    let* get = holding [ "ask_id"; "round_no"; "at" ] in
    let* ask_id = said get "ask_id" in
    let* round = round get in
    let* at = time get in
    Ok (Event.Operator_asked { ask_id; round; at })
  | Operator_answered ->
    let* get = holding [ "ask_id"; "skipped"; "responder"; "answered_at" ] in
    let* ask_id, responder, at = answered get in
    let* skipped = boolean (get "skipped") (within "skipped") in
    Ok (Event.Operator_answered { ask_id; skipped; responder; at })
  | Round_closed ->
    let* get = holding [ "round_no"; "at" ] in
    let* round = round get in
    let* at = time get in
    Ok (Event.Round_closed { round; at })
  | Seat_joined ->
    let* get = holding [ "round_no"; "seat"; "name"; "operator"; "abilities"; "at" ] in
    let* from_round = round get in
    let* seat = said get "seat" in
    let* name = said get "name" in
    let* operator = boolean (get "operator") (within "operator") in
    let* abilities = abilities (get "abilities") (within "abilities") in
    let* at = time get in
    Ok (Event.Seat_joined { from_round; seat; name; operator; abilities; at })
  | Follows_set ->
    let* get = holding [ "then"; "at" ] in
    let* follows = follows get in
    let* at = time get in
    Ok (Event.Follows_set { follows; at })
  | Ended ->
    let* ending = Trpg_ending.of_fields fields ~others:[ "kind"; "at" ] label in
    let* at = real (Option.value (List.assoc_opt "at" fields) ~default:`Null) (within "at") in
    Ok (Event.Ended { ending; at })
  | Picture_requested ->
    let* get = holding [ "request_id"; "round_no"; "at" ] in
    let* picture, at = picture get in
    Ok (Event.Picture_requested { picture; at })
  | Picture_drawn ->
    let* get = holding [ "request_id"; "round_no"; "picture"; "at" ] in
    let* picture, at = picture get in
    let* shapes = Trpg_picture.of_json (get "picture") (within "picture") in
    Ok (Event.Picture_drawn { picture; shapes; at })
  | Picture_refused ->
    let* get = holding [ "request_id"; "round_no"; "reason"; "at" ] in
    let* picture, at = picture get in
    let* reason = said get "reason" in
    Ok (Event.Picture_refused { picture; reason; at })
