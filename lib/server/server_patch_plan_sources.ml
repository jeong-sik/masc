module Changes = Patchbay_cable_changes
module Signal = Patchbay_signal
open Result.Syntax

type line = { key : string; text : string }
type citations = string list
type origin = Cited of citations | Carried of string
type t = { lines : line list; links : (string * origin) list }

(* Keep physical line numbers, including gaps. Repeated sentences in
   different places are different sources. Do not infer intent from prose. *)
let lines ~turn text =
  String.split_on_char '\n' text
  |> List.mapi (fun index text -> {key = Printf.sprintf "%d.%d" turn (index + 1); text})

let lines_json lines : Yojson.Safe.t =
  `List (List.map (fun {key; text} -> `Assoc ["id", `String key; "text", `String text]) lines)

let available lines = List.filter (fun line -> String.trim line.text <> "") lines

let strings xs = `List (List.map (fun key -> `String key) xs)

let citation_schema : Yojson.Safe.t =
  `Assoc ["type", `String "array";
          "description", `String "One or more distinct IDs of the user's plan lines that call for this change, including earlier requests.";
          "items", `Assoc ["type", `String "string"]]

let read lines input =
  let known = available lines in
  let bad = Error "Cite the distinct plan line ids for this connection." in
  let rec collect seen = function
    | [] -> Ok (List.rev seen)
    | `String id :: rest when List.exists (fun row -> String.equal row.key id) known
                              && not (List.mem id seen) ->
        collect (id :: seen) rest
    | _ -> bad
  in
  match input with
  | `List (_ :: _ as ids) -> collect [] ids
  | _ -> bad

let resolve ~lines ~previous ~added ~removed (changes : Changes.t) =
  (* A validated proposal has at most one new copy of a route. Existing
     cables keep the editor's ids. No textual address matching. *)
  let prior = Option.value ~default:[] previous in
  let addition (c : Signal.cable) =
    let same = Changes.same_route c in
    match List.find_opt (fun (route, _) -> same route) added with
    | Some (_, sources) -> Some (Cited sources)
    | None -> Option.map (fun (route : Signal.cable) -> Carried route.id) (List.find_opt same prior)
  in
  let removal (c : Signal.cable) =
    match List.assoc_opt c.id removed with
    | Some sources -> Some (Cited sources)
    | None when Option.is_some previous && not (List.exists (Changes.same_route c) prior) ->
        Some (Carried c.id)
    | None -> None
  in
  let rec bind source acc = function
    | [] -> Ok acc
    | (c : Signal.cable) :: rest ->
        match source c with
        | None -> Error "Cannot relate a checked change to the plan."
        | Some link -> bind source ((c.id, link) :: acc) rest
  in
  let* links = bind removal [] changes.removed in
  let* links = bind addition links changes.added in
  Ok {lines = available lines; links = List.rev links}

let to_json {lines; links} : Yojson.Safe.t =
  let link (id, origin) =
    let evidence = match origin with
      | Cited refs -> "sources", strings refs
      | Carried old_id -> "previous_id", `String old_id
    in
    `Assoc ["id", `String id; evidence]
  in
  `Assoc ["lines", lines_json lines; "links", `List (List.map link links)]
