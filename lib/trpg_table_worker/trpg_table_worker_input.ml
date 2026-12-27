open Trpg_table
module Tools = Trpg_table_worker_tools

type error = [ `Log_error of string ]

open Result.Syntax

(* The fields of a closed object: every one that it needs, and none that it
   does not know. *)
let closed ?(optional = []) required value label =
  let* given = Json.obj value label in
  let missing = List.filter (fun key -> not (List.mem_assoc key given)) required in
  let unknown = List.filter (fun key -> not (List.mem key required || List.mem key optional)) (List.map fst given) in
  let named how = function [] -> None | _ :: _ as keys -> Some (how ^ ": " ^ String.concat ", " keys) in
  match List.filter_map Fun.id [ named "missing fields" missing; named "no such fields" unknown ] with
  | [] -> Ok (fun key -> List.assoc_opt key given)
  | _ :: _ as problems -> Json.refuse "%s: %s" label (String.concat "; " problems)

(* A field that [closed] found, or null, which no reader takes. *)
let needed get key = Option.value (get key) ~default:`Null

(* Any text. The table says which it cannot use, by its rules. *)
let string value label = match value with
  | `String text -> Ok text
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null -> Json.refuse "%s must be text" label

let optional read get key ~default = match get key with
  | None -> Ok default
  | Some value -> read value key

let maybe read get key = match get key with
  | None -> Ok None
  | Some value -> Result.map Option.some (read value key)

(* -- The host. -- *)

let context value =
  let* get = closed [ "instance_id"; "incarnation" ] value "context" in
  let* _ = Json.words (needed get "instance_id") "instance_id" in
  let* _ = Json.words (needed get "incarnation") "incarnation" in
  Ok value

let nothing value label = match value with
  | `List [] -> Ok ()
  | `Assoc _ | `Bool _ | `Float _ | `Int _ | `Intlit _ | `List _ | `Null | `String _ ->
    Json.refuse "%s: this table binds no sources" label

let observing value =
  let* get = closed [ "context"; "binding"; "sources" ] value "lane_observe arguments" in
  let* called = context (needed get "context") in
  let* bound = closed [ "sources" ] (needed get "binding") "binding" in
  let* () = nothing (needed bound "sources") "binding.sources" in
  let* () = nothing (needed get "sources") "sources" in
  Ok called

let empty value label = Result.map (fun (_ : string -> Yojson.Safe.t option) -> ()) (closed [] value label)

let delivery value =
  let* get = closed [ "request_id"; "result" ] value "lane_host_result arguments" in
  let* request_id = string (needed get "request_id") "request_id" in
  Ok (request_id, needed get "result")

(* -- Opening. -- *)

let opening_fields = [ "premise"; "goal"; "design"; "then"; "theme"; "ruleset"; "pictures" ]

(* A call that names a proposal and anything that the proposal holds would
   open one of the two. *)
let words (package : Package.t) get = match get "design", get "premise", get "goal" with
  | Some design, premise, goal ->
    let* name = Event_reader.proposal design "design" in
    (match premise, goal, get "ruleset" with
     | None, None, None -> Ok (Flow.From name)
     | (Some _ | None), (Some _ | None), (Some _ | None) ->
       Json.refuse "an open from a design takes no premise, goal or ruleset: the proposal holds them")
  | None, Some premise, Some goal ->
    let* premise = string premise "premise" in
    let* goal = string goal "goal" in
    let* ruleset = optional string get "ruleset" ~default:package.rulesets.default.called in
    Ok (Flow.Said { premise; goal; ruleset })
  | None, (Some _ | None), (Some _ | None) -> Json.refuse "an open without a design needs a premise and a goal"

let opening (package : Package.t) get ~asked_as ~party =
  let* language = string (needed get "language") "language" in
  let* words = words package get in
  let* follows = optional Ending.next_of_json get "then" ~default:Trpg_campaigns_laws.Stop in
  let* theme = optional string get "theme" ~default:package.default_theme in
  let* pictures = optional Json.boolean get "pictures" ~default:false in
  Ok { Flow.asked_as = asked_as language words; words; follows; language; theme; party; pictures }

let scores value label =
  Json.each value label (fun label value ->
      let* get = closed [ "ability"; "score" ] value label in
      let* ability = Json.text (needed get "ability") (label ^ ".ability") in
      let* score = Json.integer (needed get "score") (label ^ ".score") in
      Ok (ability, score))

let sitter label value =
  let* get = closed [ "seat"; "name"; "operator"; "abilities" ] value label in
  let* seat = string (needed get "seat") (label ^ ".seat") in
  let* name = string (needed get "name") (label ^ ".name") in
  let* operator = Json.boolean (needed get "operator") (label ^ ".operator") in
  let* abilities = scores (needed get "abilities") (label ^ ".abilities") in
  Ok { Play.seat; name; operator; abilities }

(* -- An action. -- *)

type action =
  | Open of Flow.opening
  | Declare of { seat : string; choice : int; intent : string }
  | Close of int option
  | Sit of Play.sitter
  | Follow of Ending.next
  | Stop
  | Export of int option

type acting = { called : Yojson.Safe.t; request_id : string; asked : Yojson.Safe.t }

let acting value =
  let* get = closed [ "context"; "request_id"; "action" ] value "lane_act arguments" in
  let* called = context (needed get "context") in
  let* request_id = Json.words (needed get "request_id") "request_id" in
  Ok { called; request_id; asked = needed get "action" }

type kind = Opens | Declares | Closes | Sits | Follows | Stops | Exports

let kinds = [ "open", Opens; "declare", Declares; "resolve", Closes; "sit", Sits; "then", Follows; "end", Stops;
              "export", Exports ]

let of_kind package acting fields =
  let value = acting.asked in
  let closed ?optional required = closed ?optional ("kind" :: required) value "action" in
  let kind = Option.value (List.assoc_opt "kind" fields) ~default:`Null in
  let* kind = Json.named kinds kind "action.kind" in
  match kind with
  | Opens ->
    let* get = closed ~optional:opening_fields [ "language"; "party" ] in
    let* party = Json.each (needed get "party") "party" sitter in
    let* opening = opening package get ~asked_as:(fun _ _ -> acting.request_id) ~party in
    Ok (Open opening)
  | Declares ->
    let* get = closed [ "seat"; "option"; "intent" ] in
    let* seat = string (needed get "seat") "seat" in
    let* choice = Json.counted (needed get "option") "option" in
    let* intent = string (needed get "intent") "intent" in
    Ok (Declare { seat; choice; intent })
  | Closes ->
    let* get = closed ~optional:[ "round" ] [] in
    let* round = maybe Json.whole get "round" in
    Ok (Close round)
  | Sits ->
    let* get = closed [ "seat"; "name"; "abilities" ] in
    let* seat = string (needed get "seat") "seat" in
    let* name = string (needed get "name") "name" in
    let* abilities = scores (needed get "abilities") "abilities" in
    Ok (Sit { Play.seat; name; operator = true; abilities })
  | Follows ->
    let* get = closed [ "then" ] in
    let* next = Ending.next_of_json (needed get "then") "then" in
    Ok (Follow next)
  | Stops ->
    let* _ = closed [] in
    Ok Stop
  | Exports ->
    let* get = closed ~optional:[ "campaign" ] [] in
    let* campaign = maybe Json.counted get "campaign" in
    Ok (Export campaign)

(* What a cable sends carries pointers, never words. *)
let of_cable value =
  let* get = closed [ "action_id"; "refs"; "subject_key"; "source_event_id"; "patch_id"; "cable_id" ] value "action" in
  Json.named [ "resolve", Close None ] (needed get "action_id") "action_id"

let action package acting =
  let* fields = Json.obj acting.asked "action" in
  if List.mem_assoc "action_id" fields then of_cable acting.asked else of_kind package acting fields

(* -- A Keeper's call. -- *)

type call =
  | Table
  | Turn of { round : int; choice : int; intent : string }
  | Resolve of int
  | Open_campaign of Flow.opening
  | Propose of { premise : string; goal : string; ruleset : string; difficulty : Ruleset.difficulty; reason : string }
  | Note of { on : Design.name; note : string }

(* A Keeper's name is its seat, and every later write keeps it. *)
let most_seat = 128

let is_seat name =
  let letter = function 'a' .. 'z' | '0' .. '9' | '.' | '_' | '-' -> true | _ -> false in
  name <> "" && String.length name <= most_seat && String.for_all letter name

(* A Keeper's call has no id of its own. The table puts the campaign's number
   beside this one. *)
let asked_by seat language (words : Flow.words) =
  let said = match words with
    | Flow.Said { premise; goal; ruleset } -> [ premise; goal; ruleset ]
    | Flow.From name -> [ Event.proposal_text name ] in
  let named : Yojson.Safe.t = `List (List.map (fun text -> `String text) (seat :: language :: said)) in
  "keeper-" ^ Digestif.SHA256.(to_hex (digest_string (Yojson.Safe.to_string named)))

type tool = Reads | Turns | Resolves | Opens_campaign | Proposes | Notes

let tools = [ Tools.table, Reads; Tools.turn, Turns; Tools.resolve, Resolves; Tools.open_campaign, Opens_campaign;
              Tools.design, Proposes; Tools.design_note, Notes ]

let call_of package seat name value =
  let closed ?optional required = closed ?optional required value (name ^ " arguments") in
  let* tool = Json.named tools (`String name) "tool" in
  match tool with
  | Reads ->
    let* _ = closed [] in
    Ok Table
  | Turns ->
    let* get = closed [ "round"; "option"; "intent" ] in
    let* round = Json.counted (needed get "round") "round" in
    let* choice = Json.counted (needed get "option") "option" in
    let* intent = string (needed get "intent") "intent" in
    Ok (Turn { round; choice; intent })
  | Resolves ->
    let* get = closed [ "round" ] in
    let* round = Json.counted (needed get "round") "round" in
    Ok (Resolve round)
  | Opens_campaign ->
    let* get = closed ~optional:opening_fields [ "language" ] in
    let* opening = opening package get ~asked_as:(asked_by seat) ~party:[] in
    Ok (Open_campaign opening)
  | Proposes ->
    let* get = closed [ "premise"; "goal"; "ruleset"; "difficulty"; "reason" ] in
    let* premise = string (needed get "premise") "premise" in
    let* goal = string (needed get "goal") "goal" in
    let* ruleset = string (needed get "ruleset") "ruleset" in
    let* difficulty = Ruleset.difficulty_of_json (needed get "difficulty") "difficulty" in
    let* reason = string (needed get "reason") "reason" in
    Ok (Propose { premise; goal; ruleset; difficulty; reason })
  | Notes ->
    let* get = closed [ "proposal"; "note" ] in
    let* on = Event_reader.proposal (needed get "proposal") "proposal" in
    let* note = string (needed get "note") "note" in
    Ok (Note { on; note })

let call package value =
  match Lane_addon_call_context.of_json value with
  | Error why -> Json.refuse "%s" why
  | Ok { controller = Some _; _ } | Ok { webhook_event_id = Some _; _ } | Ok { files = _ :: _; _ } ->
    Json.refuse "this table binds no sources"
  | Ok { tool; arguments; principal; controller = None; webhook_event_id = None; files = [] } ->
    (match principal with
     | Keeper seat when is_seat seat ->
       let* call = call_of package seat tool arguments in
       Ok (seat, call)
     | Keeper _ -> Json.refuse "the caller is not named as a Keeper is"
     | Authenticated_agent _ | Host_actor _ | Operator | Anonymous -> Json.refuse "a Keeper identity is required")
