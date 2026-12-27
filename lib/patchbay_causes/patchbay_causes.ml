type visit_recipient = Keeper_visit of string | Stall_visit of string [@@deriving show]
let visit_recipient_to_yojson = function
  | Keeper_visit name -> `String name
  | Stall_visit address -> `Assoc ["stalled_at", `String address]

let visit_recipient_of_yojson = function
  | `String name -> Ok (Keeper_visit name)
  | `Assoc ["stalled_at", `String address] ->
      (match Patchbay_first_class.parse_module_addr address with
       | Ok (Mod_keeper _ | Mod_group _ | Mod_fusion _ | Mod_addon _) ->
           Ok (Stall_visit address)
       | Ok (Mod_goal _ | Mod_tasks | Mod_verifier | Mod_board _ | Mod_tool _
            | Mod_schedule _ | Mod_utility _ | Mod_walk _) | Error _ -> Error "invalid stalled destination")
  | _ -> Error "invalid cable recipient"

type cable_visit = { patch_id : string; cable_id : string; recipient : visit_recipient } [@@deriving yojson, show]
type causal_root = { root_event_id : string; revision_digest : string; visits : cable_visit list } [@@deriving yojson, show]
let text s = String.trim s <> ""
let unique values = List.compare_lengths values (List.sort_uniq Stdlib.compare values) = 0
let valid_root root =
  text root.root_event_id && text root.revision_digest && unique root.visits
  && List.for_all (fun v -> Result.is_ok (Patchbay_first_class.validate_slug v.patch_id)
                    && text v.cable_id && (match v.recipient with
                       | Keeper_visit name -> text name
                       | Stall_visit address -> text address)) root.visits
