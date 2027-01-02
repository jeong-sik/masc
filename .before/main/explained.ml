open Mac_apps.Mac_port
open Result.Syntax

let number key fields = match List.assoc_opt key fields with
  | Some (`Int it) -> Some (Float.of_int it)
  | Some (`Float it) -> Some it
  | Some (`Null | `Bool _ | `Intlit _ | `String _ | `Assoc _ | `List _) | None -> None

(* A step with the same keys, and beside a number what it stands for. Only a drag has its places further in. *)
let rec in_words ~element ~there : Yojson.Safe.t -> Yojson.Safe.t = function
  | `Assoc fields ->
    let it = match number "x" fields, number "y" fields with
      | Some x, Some y -> there { x; y }
      | (Some _ | None), _ -> None in
    let told key value = match key, value, it with
      | "element", `Int number, _ -> `String (element number)
      | "y", _, Some it -> `String (Printf.sprintf "%s, on %s" (Yojson.Safe.to_string value) it)
      | ("from" | "to"), _, _ -> in_words ~element ~there value
      | _ -> value in
    `Assoc (List.map (fun (key, value) -> key, told key value) fields)
  | (`List _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _) as value -> value

module Make (Mac : S) = struct
  module Desk_of = Desk.Make (Mac)

  let run desk (window : window option) steps arguments =
    let told number = match window with
      | Some window -> Desk_of.find desk ~pid:window.pid number
      | None -> Desk_of.told desk number in
    let rec named = function
      | [] -> Ok []
      | number :: more ->
        let* _, its = Option.to_result (told number) ~none:(Aim.not_told number) in
        let+ others = named more in
        (number, Words.which ~number its) :: others in
    let+ elements = named (List.concat_map Steps.elements steps) in
    let element number = Option.value (List.assoc_opt number elements) ~default:(string_of_int number) in
    let there at =
      Option.bind window (fun (window : window) ->
          Option.map Words.which (Desk_of.there desk ~window:window.number at)) in
    let rec each ~there steps said = match steps, said with
      | step :: steps, it :: said ->
        in_words ~element ~there it
        :: each ~there:(if Steps.goes_elsewhere step then Fun.const None else there) steps said
      | [], said | _ :: _, ([] as said) -> said in
    let told_of key (value : Yojson.Safe.t) : Yojson.Safe.t = match key, value, window with
      | "window", _, Some { number; app; _ } -> `String (Printf.sprintf "%d, of %s" number app)
      | "steps", `List said, _ -> `List (each ~there steps said)
      | _ -> value in
    let in_words : Yojson.Safe.t = match arguments with
      | `Assoc fields -> `Assoc (List.map (fun (key, value) -> key, told_of key value) fields)
      | (`List _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _) as other -> other in
    { Lane_addon_call_context.in_words;
      window = Option.map (fun ({ app; title; _ } : window) ->
          { Lane_addon_call_context.app; title = Words.cut_at Words.longest_name title }) window }
end
