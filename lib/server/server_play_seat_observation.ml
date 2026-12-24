(* See the interface. *)

(* Seat state comes from the same attached worker that accepts player input.
   The worker is asked before the Play seat lock is taken: the call can take
   seconds, and holding the lock across it made every participation change
   and handoff wait behind each guest's seat poll. *)
type t =
  | Seat_no_machine
  | Seat_machine of { controller : string option; saves_name : string option }

let nullable_string = function
  | `Null -> Ok None
  | `String value -> Ok (Some value)
  | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ | `Assoc _ -> Error ()

(* The seat reads the DOS worker's last completed observation, whose row
   carries the controller and the loaded program's saves name. Asking the
   worker instead waited behind its other calls, such as a long press, on
   every poll of every guest, and a pending seat read disables moves (#46416).
   A call that may change the controller is followed by a new observation,
   so the seat trails the worker by that one observation. *)
let read ~config =
  match Lane_addon_runtime.observation_for_export ~config
      ~access:Lane_addon_sources.Unauthenticated ~name:Machine_lane.(screen_tool_name Dos) with
  | Error refusal -> Error (Lane_addon_runtime.export_refusal_message refusal)
  | Ok None -> Error "No attached shared Add-on provides masc_dos_screen"
  | Ok (Some snapshot) ->
      let loaded = List.filter_map (fun (row : Lane_addon_types.row) ->
        Option.map (fun loaded -> loaded, row.fields) (List.assoc_opt "machine_loaded" row.fields))
        snapshot.output.rows in
      (match loaded with
       | [`Bool false, _] -> Ok Seat_no_machine
       | [`Bool true, fields] ->
           (match Option.map nullable_string (List.assoc_opt "controller" fields),
                  Option.map nullable_string (List.assoc_opt "saves_name" fields) with
            | Some (Ok controller), Some (Ok saves_name) -> Ok (Seat_machine { controller; saves_name })
            | (None | Some (Error ())), _ | _, (None | Some (Error ())) ->
                Error "DOS worker observation has invalid seat information")
       | [] | [(`Null | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ | `Assoc _), _] | _ :: _ :: _ ->
           Error "DOS worker observation has no seat information")
