type t =
  { keeper : string
  ; route : string
  ; runtime : string
  ; model : string
  }

let label choice = choice.model

let to_json choice =
  `Assoc
    [ "keeper", `String choice.keeper; "route", `String choice.route
    ; "runtime", `String choice.runtime; "model", `String choice.model ]
;;

let of_json = function
  | `Assoc fields ->
    (match List.sort (fun (a, _) (b, _) -> String.compare a b) fields with
     | [ "keeper", `String keeper; "model", `String model
       ; "route", `String route; "runtime", `String runtime ]
       when List.for_all (fun id -> String.trim id <> "") [keeper; route; runtime; model] ->
       Ok { keeper; route; runtime; model }
     | _ -> Error "Invalid model choice fields")
  | _ -> Error "A model choice must be an object"
;;

let ordered ~keeper_name lane = Runtime_lane.ordered_candidates_for ~keeper_name lane

let options ~name_of ~keeper_name lane =
  let route = Runtime_lane.id lane in
  let rec collect seen = function
    | [] -> []
    | runtime :: tail ->
      (match name_of runtime with
       | Some model when not (List.mem model seen) ->
         { keeper = keeper_name; route; runtime; model } :: collect (model :: seen) tail
       | Some _ | None -> collect seen tail)
  in
  collect [] (ordered ~keeper_name lane)
;;

let stale = "Keeper model choices have changed. Request a new list."

let prioritize ~name_of ~keeper_name choice lane =
  let chosen id = Option.equal String.equal (name_of id) (Some choice.model) in
  (* A later binding with the same public name was not an offered option.
     Rebuild the offered set even when a stored id still belongs to the lane. *)
  if List.mem choice (options ~name_of ~keeper_name lane)
  then (
    (* The person chose a model, so every account that answers it comes before
       another model does. *)
    let first, rest = List.partition chosen (ordered ~keeper_name lane) in
    Ok (Runtime_lane.make ~id:choice.route (first @ rest)))
  else Error stale
;;

(* A connector receives model names, never the configured target ID or the
   account's display name. Decline to render endpoints, mentions or markup. *)
let displayable model =
  let part s =
    s <> "" && Char.Ascii.is_alphanum s.[0] &&
    String.for_all (function
      | '0' .. '9' | 'a' .. 'z' | 'A' .. 'Z' | '-' | '_' | '.' -> true
      | _ -> false) s
  in
  match String.split_on_char ':' model with
  | [name] -> List.for_all part (String.split_on_char '/' name)
  | [name; tag] -> part tag && List.for_all part (String.split_on_char '/' name)
  | [] | _ :: _ -> false
;;

let name_of id =
  (* Never look up a person-owned runtime on behalf of a shared channel. *)
  match List.find_opt (fun (rt : Runtime_instance.t) -> String.equal rt.id id) (Runtime.get_runtimes ()) with
  | Some rt when displayable rt.model.api_name -> Some rt.model.api_name
  | Some _ | None -> None
;;

let assigned ~keeper_name =
  match Runtime_account_access.engine_keeper_admission keeper_name with
  | Registered_operator_keeper ->
    Option.bind (Keeper_meta_contract.runtime_route_of_keeper_name keeper_name) (fun route ->
      match Runtime.resolve_assignment_for_keeper ~keeper_name route with
      | `Lane lane -> Some lane
      | `Missing | `Unavailable _ -> None)
  | Active_person_keeper _ | Owner_disabled _ | Unregistered_keeper | Authz_uncertain -> None
;;

let available ~keeper_name =
  match assigned ~keeper_name with
  | None -> []
  | Some lane -> options ~name_of ~keeper_name lane
;;

let apply ~keeper_name choice lane =
  match assigned ~keeper_name with
  | Some current when current = lane ->
    prioritize ~name_of ~keeper_name choice lane
  | Some _ | None -> Error stale
;;

let for_request ~keeper_name choice lane =
  let result = match keeper_name, choice with
    | _, None -> Ok lane
    | None, Some _ -> Error stale
    | Some keeper_name, Some choice -> apply ~keeper_name choice lane
  in
  Result.map_error
    (fun detail -> Agent_core.Error.Config
       (Agent_core.Error.InvalidConfig { field = "model_choice"; detail }))
    result
;;

module For_testing = struct
  let displayable = displayable
  let options = options
  let prioritize = prioritize
end
