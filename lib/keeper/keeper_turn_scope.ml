type t = { caller_scope : Agent_core.Caller_scope.t; turn_id : int }

type decoded =
  | Turn of { keeper : Authz_types.Engine_name.t option; keeper_turn_id : int }
  | Actor of Authz_types.Engine_name.t

let encode fields =
  match Agent_core.Caller_scope.of_string (Yojson.Safe.to_string (`Assoc fields)) with
  | Ok caller_scope -> caller_scope
  | Error detail ->
    (* A serialized JSON object is never blank. *)
    invalid_arg ("Keeper_turn_scope: " ^ detail)
;;

(* The bus's entropy-backed identity generator does not fall back to a display
   counter, clock or process id if entropy is unavailable. *)
let execution_id () = `String (Agent_core.Event_bus.fresh_id ())

let keeper_json keeper_name =
  match Authz_types.Engine_name.of_string keeper_name with
  | Ok keeper -> `String (Authz_types.Engine_name.to_string keeper)
  | Error error ->
    Log.Keeper.error
      "Keeper turn scope for %S names no Keeper: not an engine name (%s); the turn's \
       events are not sent"
      keeper_name
      (Authz_id.error_to_string error);
    `Null
;;

let create ~keeper_turn_id ~keeper_name =
  let caller_scope =
    encode
      [ "execution_id", execution_id ()
      ; "keeper", keeper_json keeper_name
      ; "keeper_turn_id", `Int keeper_turn_id
      ]
  in
  { caller_scope; turn_id = keeper_turn_id }
;;

let actor_scope keeper =
  encode
    [ "execution_id", execution_id ()
    ; "keeper", `String (Authz_types.Engine_name.to_string keeper)
    ]
;;

let turn_id scope = scope.turn_id
let bus event_bus ~scope = Agent_core.Event_bus.with_caller_scope event_bus scope.caller_scope
let filter scope = Agent_core.Event_bus.filter_caller_scope scope.caller_scope

let keeper_of_name name =
  match Authz_types.Engine_name.of_string name with
  | Ok keeper -> Ok keeper
  | Error error -> Error ("invalid keeper: " ^ Authz_id.error_to_string error)
;;

let with_execution_identity execution_id decoded =
  match Agent_core.Caller_scope.of_string execution_id with
  | Ok _ -> decoded ()
  | Error detail -> Error ("invalid execution identity: " ^ detail)
;;

let decode scope =
  match Yojson.Safe.from_string (Agent_core.Caller_scope.to_string scope) with
  | `Assoc fields ->
    (match List.sort (fun (a, _) (b, _) -> String.compare a b) fields with
     | [ "execution_id", `String execution_id; "keeper", keeper; "keeper_turn_id", `Int turn_id ] ->
       with_execution_identity execution_id (fun () ->
         match keeper with
         | `Null -> Ok (Turn { keeper = None; keeper_turn_id = turn_id })
         | `String name ->
           Result.map
             (fun keeper -> Turn { keeper = Some keeper; keeper_turn_id = turn_id })
             (keeper_of_name name)
         | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _ ->
           Error "keeper must be a string or null")
     | [ "execution_id", `String execution_id; "keeper", `String name ] ->
       with_execution_identity execution_id (fun () ->
         Result.map (fun keeper -> Actor keeper) (keeper_of_name name))
     | _ -> Error "keeper scope requires execution_id and keeper, and keeper_turn_id for a turn")
  | _ -> Error "keeper scope must be an object"
  | exception Yojson.Json_error detail -> Error ("invalid keeper scope: " ^ detail)
;;

let keeper_turn_id scope =
  match decode scope with
  | Ok (Turn { keeper_turn_id; keeper = _ }) -> Ok keeper_turn_id
  | Ok (Actor _) -> Error "the scope names a Keeper and no turn"
  | Error detail -> Error detail
;;
