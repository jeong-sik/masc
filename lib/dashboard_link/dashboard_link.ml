type inbox_list =
  | Questions
  | Addon_questions
  | Tool_approvals
  | Channel_gate
  | Goal_confirmations

type screen =
  | Account
  | Account_slack
  | Models
  | Patchbay
  | Addon of string
  | Inbox
  | Inbox_item of inbox_list * string
  | Keeper_question of { keeper : string; ask_id : string }
  | Artifact of { id : string; revision : int option }
  | Keeper of string
  | Keeper_connections of string
  | Keeper_service of { keeper : string; provider_id : string }
  | Keeper_gift_windows of string
  | Keeper_postcard of { keeper : string; memory_id : string }

(* [`Path] leaves "/" alone, and a name with one would become two segments. *)
let one_segment = `Custom (`Path, "", "/")
let segment value = Uri.pct_encode ~component:one_segment value

let with_query route = function
  | [] -> route
  | query -> route ^ "?" ^ Uri.encoded_of_query (List.map (fun (key, value) -> key, [ value ]) query)
;;

let inbox = "/work/inbox"

(* Wait notifications close by exact path. Match encodeURIComponent for
   both path segments and the value of the Keeper query parameter. *)
let inbox_component = Uri.pct_encode ~component:(`Custom (`Generic, "!'()*", ""))
let keeper name = "/keepers/" ^ segment name

(* An id does not say which list it is from. The dashboard reads one without a
   source as a question. *)
let source_query = function
  | Questions -> []
  | Addon_questions -> [ "source", "addon_ask" ]
  | Tool_approvals -> [ "source", "tool_approval" ]
  | Channel_gate -> [ "source", "channel_gate" ]
  | Goal_confirmations -> [ "source", "goal_confirmation" ]
;;

let route = function
  | Account -> "/account"
  | Account_slack -> "/account/slack"
  | Models -> "/models"
  | Patchbay -> with_query "/lanes" [ "view", "patchbay" ]
  | Addon installation -> "/lanes/addons/" ^ segment installation
  | Inbox -> inbox
  | Keeper_question { keeper; ask_id } ->
    inbox ^ "/" ^ inbox_component ask_id ^ "?keeper=" ^ inbox_component keeper
  | Inbox_item (list, id) ->
    (* Both the service worker and the page close a wait by its exact URL.
       Match encodeURIComponent for the pair of installation and question. *)
    let key = match list with
      | Addon_questions -> inbox_component id
      | Questions | Tool_approvals | Channel_gate | Goal_confirmations -> segment id in
    with_query (inbox ^ "/" ^ key) (source_query list)
  | Artifact { id; revision } ->
    with_query
      ("/knowledge/artifacts/" ^ segment id)
      (Option.fold ~none:[] ~some:(fun n -> [ "revision", string_of_int n ]) revision)
  | Keeper name -> keeper name
  | Keeper_connections name -> with_query (keeper name ^ "/config") [ "section", "connections" ]
  | Keeper_service { keeper = name; provider_id } ->
    with_query (keeper name ^ "/config") [ "section", "oauth"; "provider", provider_id ]
  | Keeper_gift_windows name ->
    with_query (keeper name ^ "/portrait-candle") [ "gift-windows", "1" ]
  | Keeper_postcard { keeper = name; memory_id } ->
    with_query (keeper name ^ "/memory") [ "postcard", memory_id ]
;;

let fragment screen = "#" ^ route screen
let root = "/dashboard"
let under_root = root ^ "/"
let assets_prefix = under_root ^ "assets/"
let path screen = root ^ fragment screen
