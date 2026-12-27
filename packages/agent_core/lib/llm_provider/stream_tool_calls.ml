module Index_map = Map.Make (Int)
module Id_map = Map.Make (String)

type origin =
  | Provider_supplied
  | Agent_core_allocated

type call =
  { block_index : int
  ; wire_index : int
  ; id : string
  ; origin : origin
  }

type t =
  { by_id : call Id_map.t
  ; by_wire_index : call list Index_map.t
  }

let empty = { by_id = Id_map.empty; by_wire_index = Index_map.empty }
let is_empty t = Id_map.is_empty t.by_id

let calls_at ~wire_index t =
  Index_map.find_opt wire_index t.by_wire_index |> Option.value ~default:[]
;;

let add call t =
  let there = call :: calls_at ~wire_index:call.wire_index t in
  { by_id = Id_map.add call.id call t.by_id
  ; by_wire_index = Index_map.add call.wire_index there t.by_wire_index
  }
;;

let block_indices t = Id_map.fold (fun _ call indices -> call.block_index :: indices) t.by_id []

let only_call_at ~wire_index t =
  match calls_at ~wire_index t with
  | [ call ] -> Some call
  | [] | _ :: _ :: _ -> None
;;

type unnamed =
  | Continues_its_index
  | Is_a_new_call

let ambiguous =
  "ambiguous_tool_call_index: id-less continuation follows multiple tool identities"
;;

let late_id =
  "late_provider_tool_call_id: provider identity arrived after an AGENT_CORE identity was \
   emitted"
;;

let moved_id =
  "provider_tool_call_id_route_conflict: one provider identity used multiple wire routes"
;;

let find_named t ~wire_index id =
  match Id_map.find_opt id t.by_id, only_call_at ~wire_index t with
  | Some call, _ when Int.equal call.wire_index wire_index -> Ok (Some call)
  | Some _, _ -> Error moved_id
  | None, Some { origin = Agent_core_allocated; _ } -> Error late_id
  | None, (Some { origin = Provider_supplied; _ } | None) -> Ok None
;;

let find t ~wire_index ~id ~unnamed =
  match id, unnamed with
  | Some id, (Continues_its_index | Is_a_new_call) -> find_named t ~wire_index id
  | None, Is_a_new_call -> Ok None
  | None, Continues_its_index ->
    (match calls_at ~wire_index t with
     | [] -> Ok None
     | [ call ] -> Ok (Some call)
     | _ :: _ :: _ -> Error ambiguous)
;;
