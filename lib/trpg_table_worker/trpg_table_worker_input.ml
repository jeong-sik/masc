open Trpg_table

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

let opening (package : Package.t) get ~asked_as ~party =
  let* premise = string (needed get "premise") "premise" in
  let* goal = string (needed get "goal") "goal" in
  let* language = string (needed get "language") "language" in
  let* ruleset = optional string get "ruleset" ~default:package.rulesets.default.called in
  let* follows = optional Ending.next_of_json get "then" ~default:Trpg_campaigns_laws.Stop in
  let* theme = optional string get "theme" ~default:package.default_theme in
  let* pictures = optional Json.boolean get "pictures" ~default:false in
  Ok { Flow.asked_as; premise; goal; ruleset; follows; language; theme; party; pictures }

let scores value label =
  Json.each value label (fun label value ->
      let* get = closed [ "ability"; "score" ] value label in
      let* ability = Json.text (needed get "ability") (label ^ ".ability") in
      let* score = Json.integer (needed get "score") (label ^ ".score") in
      Ok (ability, score))

let sitter label value =
  let* get = closed ~optional:[ "abilities" ] [ "seat"; "name"; "operator" ] value label in
  let* seat = string (needed get "seat") (label ^ ".seat") in
  let* name = string (needed get "name") (label ^ ".name") in
  let* operator = Json.boolean (needed get "operator") (label ^ ".operator") in
  let* abilities = maybe scores get "abilities" in
  Ok { Play.seat; name; operator; abilities }

(* -- An action. -- *)

type action =
  | Open of Flow.opening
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

type kind = Opens | Closes | Sits | Follows | Stops | Exports

let kinds = [ "open", Opens; "resolve", Closes; "sit", Sits; "then", Follows; "end", Stops; "export", Exports ]

let of_kind package acting fields =
  let value = acting.asked in
  let closed ?optional required = closed ?optional ("kind" :: required) value "action" in
  let kind = Option.value (List.assoc_opt "kind" fields) ~default:`Null in
  let* kind = Json.named kinds kind "action.kind" in
  match kind with
  | Opens ->
    let* get = closed ~optional:[ "then"; "theme"; "ruleset"; "pictures" ] [ "premise"; "goal"; "language"; "party" ] in
    let* party = Json.each (needed get "party") "party" sitter in
    let* opening = opening package get ~asked_as:acting.request_id ~party in
    Ok (Open opening)
  | Closes ->
    let* get = closed ~optional:[ "round" ] [] in
    let* round = maybe Json.whole get "round" in
    Ok (Close round)
  | Sits ->
    let* get = closed ~optional:[ "abilities" ] [ "seat"; "name" ] in
    let* seat = string (needed get "seat") "seat" in
    let* name = string (needed get "name") "name" in
    let* abilities = maybe scores get "abilities" in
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
