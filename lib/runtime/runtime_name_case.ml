open Runtime_schema

type named =
  | Order
  | Account
  | Model of Runtime_service.t
[@@deriving eq]

type t =
  { named : named
  ; name : string
  ; known : string
  }

let equal_but_for_case left right =
  String.equal (String.lowercase_ascii left) (String.lowercase_ascii right)
;;

let same (named, name) (other, known) = equal_named named other && String.equal name known

let differs_only_in_case (named, name) (other, known) =
  equal_named named other && equal_but_for_case name known && not (String.equal name known)
;;

(* A model is named where a step calls it and where its service describes it. *)
let names (config : config) =
  let described (service : service) =
    List.map (fun (model : service_model) -> Model service.name, model.spec.api_name) service.models
  in
  let called (_, steps) =
    List.map (fun ({ step; _ } : answered_step) -> Model step.service, step.model) steps
  in
  List.map (fun (order : order) -> Order, order.id) config.orders.declared
  @ List.map (fun (account : provider) -> Account, account.id) config.providers
  @ List.concat_map described config.orders.services
  @ List.concat_map called (steps_by_place config)
;;

(* The names the file has already come first, so each new one is held against
   them, and against the new ones before it. *)
let clashes ~known names =
  let is_known name = List.exists (same name) known in
  let before, fresh = List.partition is_known names in
  let _, found =
    List.fold_left
      (fun (seen, found) ((named, written) as name) ->
         if List.exists (same name) seen
         then seen, found
         else
           ( seen @ [ name ]
           , match List.find_opt (differs_only_in_case name) seen with
             | None -> found
             | Some (_, known) -> { named; name = written; known } :: found ))
      (before, [])
      fresh
  in
  List.rev found
;;

let added ~on_disk config =
  let now = names config in
  match clashes ~known:[] now with
  | [] -> []
  | _ :: _ -> clashes ~known:(Option.fold ~none:[] ~some:names (on_disk ())) now
;;

let to_string { named; name; known } =
  let what, instead =
    match named with
    | Order -> "order", "give it another name"
    | Account -> "account", "give it another name"
    | Model service -> Runtime_service.name service ^ " model", "write one of the two everywhere"
  in
  Printf.sprintf "%s %S differs from %S only in upper and lower case; %s" what name known instead
;;
