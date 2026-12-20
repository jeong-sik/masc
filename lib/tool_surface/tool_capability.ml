(* Typed tool dispatch capability.
   See tool_capability.mli for the contract. *)

type kind = Tool_catalog.execution_policy_axis =
  | Read_only
  | Mcp_context_required
  | Idempotent

let to_string = function
  | Read_only -> "read_only"
  | Mcp_context_required -> "mcp_context_required"
  | Idempotent -> "idempotent"
;;

let all_kinds = Tool_catalog.execution_policy_axes
let of_string name = List.find_opt (fun kind -> String.equal (to_string kind) name) all_kinds

module Set = Stdlib.Set.Make (struct
    type t = kind

    let compare a b =
      (* Stable ordering by [to_string] so set comparisons are deterministic. *)
      String.compare (to_string a) (to_string b)
    ;;
  end)

let allows metadata kind = Option.value (Tool_catalog.declared metadata kind) ~default:false

let has kind tool_name = allows (Tool_catalog.metadata tool_name) kind

let granted tool_name =
  let metadata = Tool_catalog.metadata tool_name in
  List.fold_left
    (fun acc kind -> if allows metadata kind then Set.add kind acc else acc)
    Set.empty
    all_kinds
;;

let check ~required ~granted =
  let missing = Set.diff required granted in
  if Set.is_empty missing then Stdlib.Result.Ok () else Stdlib.Result.Error missing
;;
