type slug = string [@@deriving eq, ord]

let max_slug_length = 64

let is_ascii_whitespace = function
  | ' ' | '\t' | '\n' | '\r' -> true
  | _ -> false

let has_whitespace s =
  let len = String.length s in
  let rec loop i =
    if i >= len then false
    else if is_ascii_whitespace s.[i] then true
    else loop (i + 1)
  in
  loop 0

let contains_char ch s = Option.is_some (String.index_opt s ch)

let is_slug_alnum = function
  | 'a' .. 'z' | '0' .. '9' -> true
  | _ -> false

let validate_slug raw =
  let len = String.length raw in
  if len = 0 then
    Error "slug must not be empty"
  else if len > max_slug_length then
    Error
      (Printf.sprintf "slug '%s' exceeds maximum length %d" raw max_slug_length)
  else if not (is_slug_alnum raw.[0]) || not (is_slug_alnum raw.[len - 1]) then
    Error
      (Printf.sprintf
         "slug '%s' must start and end with lowercase ASCII alphanumeric [a-z0-9]"
         raw)
  else
    let rec check prev_hyphen i =
      if i >= len then
        Ok raw
      else
        let ch = raw.[i] in
        if is_slug_alnum ch then
          check false (i + 1)
        else if Char.equal ch '-' then
          if prev_hyphen then
            Error
              (Printf.sprintf "slug '%s' must not contain consecutive hyphens"
                 raw)
          else
            check true (i + 1)
        else
          Error
            (Printf.sprintf
               "slug '%s' contains invalid character %C (allowed: [a-z0-9-])" raw
               ch)
    in
    check false 0

let slug_to_string s = s

let validate_plain_ident ~context raw =
  if String_util.is_blank raw then
    Error (Printf.sprintf "%s must not be blank" context)
  else if has_whitespace raw then
    Error (Printf.sprintf "%s '%s' must not contain whitespace" context raw)
  else if contains_char '.' raw then
    Error (Printf.sprintf "%s '%s' must not contain '.'" context raw)
  else
    Ok raw

(* Ports never contain dots. Resolve the direction at the final port
   boundary, even when the module ID itself contains [.out.] or [.in.]. *)
let split_jack ~marker raw =
  let error () =
    Error (Printf.sprintf "endpoint '%s' must end in '%s' and a port" raw marker)
  in
  match String.rindex_opt raw '.' with
  | None -> error ()
  | Some last ->
      let start = last + 1 - String.length marker in
      if start <= 0 || last + 1 = String.length raw
         || not (String.equal marker (String.sub raw start (String.length marker)))
      then error ()
      else Ok (String.sub raw 0 start, String.sub raw (last + 1) (String.length raw - last - 1))

(* A jack identifies a Keeper without checking its registration. The
   runtime separately checks the recipient's identity before delivery. *)
let keeper_component name =
  if String_util.is_blank name || has_whitespace name || contains_char '/' name
     || String.equal name "." || String.equal name ".."
  then Error "invalid Keeper name"
  else Ok name

let validate_keeper_name name =
  Result.map Keeper_id.Keeper_name.to_string (Keeper_id.Keeper_name.of_string name)

let goal_component id =
  match Goal_id_rule.validate id with
  | Ok () -> Ok id
  | Error error -> Error (Goal_id_rule.error_to_string error)

type goal_scope =
  | All_goals
  | Specific_goal of string
[@@deriving eq, ord]

type board_scope =
  | All_boards
  | Sub_board of slug
[@@deriving eq, ord]

type module_addr =
  | Mod_keeper of string
  | Mod_group of slug
  | Mod_goal of goal_scope
  | Mod_tasks
  | Mod_verifier
  | Mod_panel of slug
  | Mod_board of board_scope
  | Mod_schedule of string
  | Mod_addon of { run_id : string; installation_id : string }
  | Mod_tool of string
  | Mod_utility of slug
  | Mod_walk of slug
[@@deriving eq, ord]

(* A leading dot cannot occur in a plain identifier. Only this tagged form
   decodes percent escapes: the literal ID [radio%2Eam] stays distinct from
   [radio.am]. Escaping every dot keeps jack markers out of the component. *)
let tagged_component id =
  "." ^ Uri.pct_encode ~component:(`Custom (`Generic, "!'()*", ".")) id

let schedule_component id =
  if String.exists (fun c -> c <= ' ' || c = '\127' || c = '.') id then
    tagged_component id
  else id

(* The first slash of an Add-on's address ends its run id. *)
let addon_component id =
  if String.exists (fun c -> is_ascii_whitespace c || c = '.' || c = '/') id
  then tagged_component id
  else id

let parse_component ~context ~write component =
  let id =
    match String.split_first ~sep:"." component with
    | Some ("", encoded) -> Uri.pct_decode encoded
    | Some _ | None -> component
  in
  if String_util.is_blank id || not (String.is_valid_utf_8 id) then
    Error (Printf.sprintf "invalid %s '%s'" context component)
  else if not (String.equal (write id) component) then
    Error (Printf.sprintf "an address writes %s '%s' as '%s'" context id (write id))
  else Ok id

let module_addr_to_string = function
  | Mod_keeper name -> "keeper:" ^ name
  | Mod_group id -> "group:" ^ id
  | Mod_goal All_goals -> "domain:goals"
  | Mod_goal (Specific_goal gid) -> "goal:" ^ gid
  | Mod_tasks -> "domain:tasks"
  | Mod_verifier -> "domain:verifier"
  | Mod_panel id -> "panel:" ^ id
  | Mod_board All_boards -> "domain:board"
  | Mod_board (Sub_board sb) -> "board:" ^ sb
  | Mod_schedule id -> "schedule:" ^ schedule_component id
  | Mod_addon { run_id; installation_id } ->
      Printf.sprintf "addon:%s/%s" (addon_component run_id)
        (addon_component installation_id)
  | Mod_tool name -> "tool:" ^ name
  | Mod_utility id -> "utility:" ^ id
  | Mod_walk id -> "walk:" ^ id

let schedule_id_of_module_addr = function
  | Mod_schedule id -> Some id
  | Mod_keeper _ | Mod_group _ | Mod_goal _ | Mod_tasks | Mod_verifier
  | Mod_panel _ | Mod_board _ | Mod_addon _ | Mod_tool _ | Mod_utility _
  | Mod_walk _ ->
      None

let parse_module_addr raw =
  match String.split_first ~sep:":" raw with
  | None ->
      Error
        (Printf.sprintf "module address '%s' must use '<kind>:<id>' syntax" raw)
  | Some ("keeper", name) ->
      Result.map
        (fun v -> Mod_keeper v)
        (keeper_component name)
  | Some ("group", gid) ->
      Result.map_error
        (fun e -> "invalid group id: " ^ e)
        (Result.map (fun s -> Mod_group s) (validate_slug gid))
  | Some ("goal", gid) ->
      Result.map
        (fun v -> Mod_goal (Specific_goal v))
        (goal_component gid)
  | Some ("panel", fid) ->
      Result.map_error
        (fun e -> "invalid panel id: " ^ e)
        (Result.map (fun s -> Mod_panel s) (validate_slug fid))
  | Some ("board", sb) ->
      Result.map_error
        (fun e -> "invalid sub-board slug: " ^ e)
        (Result.map (fun s -> Mod_board (Sub_board s)) (validate_slug sb))
  | Some ("schedule", sid) ->
      Result.map
        (fun id -> Mod_schedule id)
        (parse_component ~context:"schedule id" ~write:schedule_component sid)
  | Some ("addon", rest) -> (
      match String.split_first ~sep:"/" rest with
      | None ->
          Error
            (Printf.sprintf
               "addon address '%s' must use 'addon:<run_id>/<installation_id>'"
               raw)
      | Some (run_id, installation_id) ->
          Result.bind
            (parse_component ~context:"addon run_id" ~write:addon_component
               run_id)
            (fun r ->
              Result.map
                (fun inst -> Mod_addon { run_id = r; installation_id = inst })
                (parse_component ~context:"addon installation_id"
                   ~write:addon_component installation_id)))
  | Some ("tool", name) ->
      Result.map
        (fun v -> Mod_tool v)
        (validate_plain_ident ~context:"tool name" name)
  | Some ("utility", uid) ->
      Result.map_error
        (fun e -> "invalid utility id: " ^ e)
        (Result.map (fun s -> Mod_utility s) (validate_slug uid))
  | Some ("walk", wid) ->
      Result.map_error
        (fun e -> "invalid walk id: " ^ e)
        (Result.map (fun s -> Mod_walk s) (validate_slug wid))
  | Some ("domain", src) -> (
      match src with
      | "goals" -> Ok (Mod_goal All_goals)
      | "tasks" -> Ok Mod_tasks
      | "verifier" -> Ok Mod_verifier
      | "board" -> Ok (Mod_board All_boards)
      | other ->
          Error
            (Printf.sprintf
               "unknown domain source '%s' (expected goals, tasks, verifier, or board)"
               other))
  | Some (prefix, _) ->
      Error (Printf.sprintf "unknown module address prefix '%s'" prefix)

let is_output_only_addr = function
  | Mod_keeper _ | Mod_group _ | Mod_panel _ | Mod_addon _ | Mod_utility _
  | Mod_walk _ ->
      false
  | Mod_goal _
  | Mod_tasks
  | Mod_verifier
  | Mod_board _
  | Mod_schedule _
  | Mod_tool _ ->
      true

type utility_kind =
  | Util_gate
  | Util_panel_seat
  | Util_switch of string list

type out_port =
  | Out_all
  | Out_turn_closed
  | Out_connector_message
  (* A post in a channel that calls the Keeper's registered owner (RFC
     a-cable-brings-the-posts-that-call-the-owner D1). *)
  | Out_owner_mention
  (* A turn's answer to the originating conversation. Only this source
     carries the review walk its cable names. *)
  | Out_connector_answer of { review : slug option }
  (* A tool call of the Keeper at the Gate, before it runs. Its cable names the
     judge that reads it (RFC
     a-patch-chooses-what-sits-in-an-agent-core-hook §2.3). *)
  | Out_tool_input of { judge : slug option }
  | Out_approval_requested
  | Out_approval_approved
  | Out_approval_rejected
  | Out_task_submitted
  | Out_task_created
  | Out_task_claimed
  | Out_task_started
  | Out_task_done
  | Out_task_cancelled
  | Out_verdict_approved
  | Out_verdict_rejected
  | Out_verdict_stopped
  | Out_group_all_idle
  | Out_goal_phase_changed
  | Out_goal_executing
  | Out_goal_verifying
  | Out_goal_awaiting_confirmation
  | Out_goal_completed
  | Out_goal_blocked
  | Out_goal_paused
  | Out_goal_dropped
  | Out_goal_measured
  | Out_goal_criterion_reviewed
  | Out_panel_settled
  | Out_panel_degraded
  | Out_board_post_published
  | Out_board_comment_published
  | Out_board_upvoted
  | Out_schedule_tick
  | Out_addon_output of string
  | Out_addon_exact of string
  | Out_addon_action_completed of string
  | Out_tool_called
  | Out_tool_succeeded
  | Out_tool_failed
  | Out_utility_fire
  | Out_switch_branch of string
  | Out_walk_answered
  | Out_walk_blocked
  | Out_walk_failed
  | Out_check_passed
  | Out_check_failed
  | Out_check_stopped
  | Out_check_invalid
[@@deriving eq]

(* An add-on's exact output and its announced output may share a name, so a
   request for the first rings a jack of its own. *)
let exact_prefix = "exact:"

let out_port_to_string = function
  | Out_all -> "all"
  | Out_turn_closed -> "turn_closed"
  | Out_connector_message -> "connector_message"
  | Out_owner_mention -> "owner_mention"
  | Out_connector_answer _ -> "connector_answer"
  | Out_tool_input _ -> "tool_input"
  | Out_approval_requested -> "approval_requested"
  | Out_approval_approved -> "approval_approved"
  | Out_approval_rejected -> "approval_rejected"
  | Out_task_submitted -> "task_submitted"
  | Out_task_created -> "task_created"
  | Out_task_claimed -> "task_claimed"
  | Out_task_started -> "task_started"
  | Out_task_done -> "task_done"
  | Out_task_cancelled -> "task_cancelled"
  | Out_verdict_approved -> "verdict_approved"
  | Out_verdict_rejected -> "verdict_rejected"
  | Out_verdict_stopped -> "verdict_stopped"
  | Out_group_all_idle -> "all_idle"
  | Out_goal_phase_changed -> "phase_changed"
  | Out_goal_executing -> "executing"
  | Out_goal_verifying -> "verifying"
  | Out_goal_awaiting_confirmation -> "awaiting_confirmation"
  | Out_goal_completed -> "completed"
  | Out_goal_blocked -> "blocked"
  | Out_goal_paused -> "paused"
  | Out_goal_dropped -> "dropped"
  | Out_goal_measured -> "measured"
  | Out_goal_criterion_reviewed -> "criterion_reviewed"
  | Out_panel_settled -> "settled"
  | Out_panel_degraded -> "degraded"
  | Out_board_post_published -> "post_published"
  | Out_board_comment_published -> "comment_published"
  | Out_board_upvoted -> "upvoted"
  | Out_schedule_tick -> "tick"
  | Out_addon_output id -> id
  | Out_addon_exact id -> exact_prefix ^ id
  | Out_addon_action_completed id -> "action_completed:" ^ id
  | Out_tool_called -> "called"
  | Out_tool_succeeded -> "succeeded"
  | Out_tool_failed -> "failed"
  | Out_utility_fire -> "fire"
  | Out_switch_branch br -> "branch:" ^ br
  | Out_walk_answered -> "answered"
  | Out_walk_blocked -> "blocked"
  | Out_walk_failed -> "failed"
  | Out_check_passed -> "check_passed"
  | Out_check_failed -> "check_failed"
  | Out_check_stopped -> "check_stopped"
  | Out_check_invalid -> "check_invalid"

type payload_ref_kind =
  | Task_ref
  | Goal_ref
  | Verification_ref
  | Addon_output_ref
  | Exact_request_ref
  | Board_post_ref
  | Panel_run_ref
  | Schedule_occurrence_ref
  | Walk_result_ref
  | Check_ref
[@@deriving eq]

let all_payload_ref_kinds =
  [
    Task_ref;
    Goal_ref;
    Verification_ref;

    Addon_output_ref;
    Exact_request_ref;
    Board_post_ref;

    Panel_run_ref;
    Schedule_occurrence_ref;
    Walk_result_ref;
    Check_ref;
  ]

let payload_ref_kind_to_string = function
  | Task_ref -> "task"
  | Goal_ref -> "goal"
  | Verification_ref -> "verification"
  | Addon_output_ref -> "addon_output"
  | Exact_request_ref -> "exact_request"
  | Board_post_ref -> "board_post"
  | Panel_run_ref -> "panel_run"
  | Schedule_occurrence_ref -> "schedule_occurrence"
  | Walk_result_ref -> "walk_result"
  | Check_ref -> "check"

let payload_ref_kind_of_string = function
  | "task" -> Some Task_ref
  | "goal" -> Some Goal_ref
  | "verification" -> Some Verification_ref
  | "addon_output" -> Some Addon_output_ref
  | "exact_request" -> Some Exact_request_ref
  | "board_post" -> Some Board_post_ref
  | "panel_run" -> Some Panel_run_ref
  | "schedule_occurrence" -> Some Schedule_occurrence_ref
  | "walk_result" -> Some Walk_result_ref
  | "check" -> Some Check_ref
  | _ -> None

let produced_ref_kinds = function
  | Out_group_all_idle -> []
  (* [out.all] does not hear an add-on ask for an exact output
     ([Patchbay_signal.heard_on_all]). *)
  | Out_all ->
      List.filter
        (fun kind -> not (equal_payload_ref_kind kind Exact_request_ref))
        all_payload_ref_kinds
  | Out_turn_closed
  | Out_addon_action_completed _
  | Out_tool_called
  | Out_tool_succeeded
  | Out_tool_failed
  | Out_utility_fire
  | Out_switch_branch _ ->
      all_payload_ref_kinds
  | Out_task_created
  | Out_task_claimed
  | Out_task_started
  | Out_task_done
  | Out_task_cancelled
  | Out_approval_requested
  | Out_approval_approved
  | Out_approval_rejected ->
      [ Task_ref; Goal_ref ]
  | Out_task_submitted | Out_verdict_approved | Out_verdict_rejected | Out_verdict_stopped ->
      [ Verification_ref; Task_ref; Goal_ref ]
  | Out_goal_phase_changed
  | Out_goal_executing
  | Out_goal_verifying
  | Out_goal_awaiting_confirmation
  | Out_goal_completed
  | Out_goal_blocked
  | Out_goal_paused
  | Out_goal_dropped
  | Out_goal_measured
  | Out_goal_criterion_reviewed ->
      [ Goal_ref ]
  | Out_panel_settled | Out_panel_degraded -> [ Panel_run_ref ]
  | Out_schedule_tick -> [ Schedule_occurrence_ref ]
  | Out_board_post_published | Out_board_comment_published | Out_board_upvoted ->
      [ Board_post_ref ]
  | Out_addon_output _ -> [ Addon_output_ref ]
  | Out_addon_exact _ -> [ Exact_request_ref ]
  (* An answered walk points to its stored answer. A block or a failure
     carries a closed code and no pointer. *)
  | Out_walk_answered -> [ Walk_result_ref ]
  | Out_walk_blocked | Out_walk_failed -> []
  (* A connector message and a turn's answer to a channel are no stored revision
     a pointer could name, and neither is a tool call that has not run. The host
     follows their cables itself, once for each, and no cable delivers them. *)
  | Out_connector_message | Out_owner_mention | Out_connector_answer _
  | Out_tool_input _ -> []
  (* Every end points at its run in the record of check runs. A deliberation
     reads the run there. *)
  | Out_check_passed | Out_check_failed | Out_check_stopped
  | Out_check_invalid ->
      [ Check_ref; Task_ref; Goal_ref ]

type payload_ref = {
  kind : payload_ref_kind;
  id : string;
  revision_digest : string;
}
[@@deriving eq]

type ref_requirement =
  | Req_any
  | Req_all_of of payload_ref_kind list
  | Req_at_least_one_of of payload_ref_kind list

type in_port =
  | In_keeper_inbox
  | In_group_dispatch_one
  | In_group_route_owner
  | In_group_broadcast
  | In_group_quorum of int
  | In_panel_deliberate
  | In_addon_refresh
  | In_addon_act of string
  | In_utility_trigger
  | In_walk_run
  | In_connector_turn
  | In_connector_reply
  | In_tool_run
[@@deriving eq, ord]

let in_port_to_string = function
  | In_keeper_inbox -> "inbox"
  | In_group_dispatch_one -> "dispatch_one"
  | In_group_route_owner -> "route_owner"
  | In_group_broadcast -> "broadcast"
  | In_group_quorum k -> Printf.sprintf "quorum:%d" k
  | In_panel_deliberate -> "deliberate"
  | In_addon_refresh -> "refresh"
  | In_addon_act id -> "act:" ^ id
  | In_utility_trigger -> "trigger"
  | In_walk_run -> "run"
  | In_connector_turn -> "connector_turn"
  | In_connector_reply -> "connector_reply"
  | In_tool_run -> "tool_run"

type port_authority =
  | Any_patch
  | Vouching_patch
  | Operator_patch

let port_authority = function
  (* A walk runs a Keeper's persona and runtime on the event, as an add-on
     action or a deliberation acts on it. A cable into a call's run
     lets a judge answer where the operator's Gate would (RFC
     a-patch-chooses-what-sits-in-an-agent-core-hook §2.3). *)
  | In_addon_act _ | In_panel_deliberate | In_walk_run | In_tool_run ->
      Operator_patch
  (* A connector turn lets a person outside masc open the Keeper's turn, and a
     connector reply speaks for the Keeper to that person. Whose Keeper it is
     decides both. *)
  | In_connector_turn | In_connector_reply -> Vouching_patch
  | In_keeper_inbox
  | In_group_dispatch_one
  | In_group_route_owner
  | In_group_broadcast
  | In_group_quorum _
  | In_addon_refresh
  | In_utility_trigger ->
      Any_patch

let requires_operator_authority_in_port port =
  match port_authority port with
  | Operator_patch -> true
  | Vouching_patch | Any_patch -> false

let required_refs_of_in_port = function
  | In_group_route_owner -> Req_all_of [ Task_ref ]
  (* A walk reads the record its event points at, as a deliberation does. *)
  | In_panel_deliberate | In_walk_run -> Req_at_least_one_of all_payload_ref_kinds
  | In_keeper_inbox
  | In_group_dispatch_one
  | In_group_broadcast
  | In_group_quorum _
  | In_addon_refresh
  | In_addon_act _
  | In_utility_trigger
  | In_connector_turn
  | In_connector_reply
  | In_tool_run ->
      Req_any

type wake_mode =
  | Wake_steer
  | Wake_now
  | Wake_at_tick
  | Wake_carry
[@@deriving eq, enumerate]

let wake_mode_to_string = function
  | Wake_steer -> "steer"
  | Wake_now -> "now"
  | Wake_at_tick -> "at_tick"
  | Wake_carry -> "carry"

let wake_mode_names = List.map wake_mode_to_string all_of_wake_mode

let wake_mode_of_string raw =
  List.find_opt (fun mode -> String.equal raw (wake_mode_to_string mode)) all_of_wake_mode

type out_jack = {
  owner : module_addr;
  port : out_port;
}

type in_jack = {
  target : module_addr;
  port : in_port;
}

let strip_prefix ~prefix s =
  if String.starts_with ~prefix s then
    let plen = String.length prefix in
    Some (String.sub s plen (String.length s - plen))
  else
    None

let parse_strict_positive_int raw =
  let len = String.length raw in
  if len = 0 then
    Error "expected positive integer, got empty string"
  else
    let rec all_digits i =
      if i >= len then true
      else
        match raw.[i] with
        | '0' .. '9' -> all_digits (i + 1)
        | _ -> false
    in
    if not (all_digits 0) then
      Error (Printf.sprintf "expected positive integer, got '%s'" raw)
    else
      match int_of_string_opt raw with
      | Some n when n >= 1 -> Ok n
      | Some n -> Error (Printf.sprintf "quorum must be >= 1, got %d" n)
      | None -> Error (Printf.sprintf "integer overflow in '%s'" raw)

let parse_out_port_for_owner owner port_raw =
  if String_util.is_blank port_raw then
    Error "output port must not be blank"
  else if has_whitespace port_raw then
    Error (Printf.sprintf "output port '%s' must not contain whitespace" port_raw)
  else
    match owner with
    | Mod_keeper _ -> (
        match port_raw with
        | "all" -> Ok Out_all
        | "turn_closed" -> Ok Out_turn_closed
        | "connector_message" -> Ok Out_connector_message
        | "owner_mention" -> Ok Out_owner_mention
        (* A cable's [review] line names the reviewer and its [judge] line the
           judge; the address names none ({!with_connector_review},
           {!with_tool_judge}). *)
        | "connector_answer" -> Ok (Out_connector_answer { review = None })
        | "tool_input" -> Ok (Out_tool_input { judge = None })
        | "approval_requested" -> Ok Out_approval_requested
        | "approval_approved" -> Ok Out_approval_approved
        | "approval_rejected" -> Ok Out_approval_rejected
        | "task_submitted" -> Ok Out_task_submitted
        | "task_created" -> Ok Out_task_created
        | "verdict_approved" -> Ok Out_verdict_approved
        | "verdict_rejected" -> Ok Out_verdict_rejected
        | "verdict_stopped" -> Ok Out_verdict_stopped
        | "check_passed" -> Ok Out_check_passed
        | "check_failed" -> Ok Out_check_failed
        | "check_stopped" -> Ok Out_check_stopped
        | "check_invalid" -> Ok Out_check_invalid
        | other ->
            Error (Printf.sprintf "keeper does not expose out.%s" other))
    | Mod_group _ -> (
        match port_raw with
        | "all" -> Ok Out_all
        | "task_submitted" -> Ok Out_task_submitted
        | "task_created" -> Ok Out_task_created
        | "verdict_approved" -> Ok Out_verdict_approved
        | "verdict_rejected" -> Ok Out_verdict_rejected
        | "verdict_stopped" -> Ok Out_verdict_stopped
        | "turn_closed" -> Ok Out_turn_closed
        | "approval_requested" -> Ok Out_approval_requested
        | "approval_approved" -> Ok Out_approval_approved
        | "approval_rejected" -> Ok Out_approval_rejected
        | "all_idle" -> Ok Out_group_all_idle
        | "check_passed" -> Ok Out_check_passed
        | "check_failed" -> Ok Out_check_failed
        | "check_stopped" -> Ok Out_check_stopped
        | "check_invalid" -> Ok Out_check_invalid
        | other ->
            Error (Printf.sprintf "group does not expose out.%s" other))
    | Mod_goal _ -> (
        match port_raw with
        | "all" -> Ok Out_all
        | "phase_changed" -> Ok Out_goal_phase_changed
        | "executing" -> Ok Out_goal_executing
        | "verifying" -> Ok Out_goal_verifying
        | "awaiting_confirmation" -> Ok Out_goal_awaiting_confirmation
        | "completed" -> Ok Out_goal_completed
        | "blocked" -> Ok Out_goal_blocked
        | "paused" -> Ok Out_goal_paused
        | "dropped" -> Ok Out_goal_dropped
        | "measured" -> Ok Out_goal_measured
        | "criterion_reviewed" -> Ok Out_goal_criterion_reviewed
        | other -> Error (Printf.sprintf "goal does not expose out.%s" other))
    | Mod_tasks -> (
        match port_raw with
        | "all" -> Ok Out_all
        | "task_submitted" -> Ok Out_task_submitted
        | "task_created" -> Ok Out_task_created
        | "task_claimed" -> Ok Out_task_claimed
        | "task_started" -> Ok Out_task_started
        | "task_done" -> Ok Out_task_done
        | "task_cancelled" -> Ok Out_task_cancelled
        | other ->
            Error (Printf.sprintf "domain:tasks does not expose out.%s" other))
    | Mod_verifier -> (
        match port_raw with
        | "all" -> Ok Out_all
        | "verdict_approved" -> Ok Out_verdict_approved
        | "verdict_rejected" -> Ok Out_verdict_rejected
        | "verdict_stopped" -> Ok Out_verdict_stopped
        | other ->
            Error
              (Printf.sprintf "domain:verifier does not expose out.%s" other))
    | Mod_panel _ -> (
        match port_raw with
        | "all" -> Ok Out_all
        | "settled" -> Ok Out_panel_settled
        | "degraded" -> Ok Out_panel_degraded
        | other ->
            Error (Printf.sprintf "panel does not expose out.%s" other))
    | Mod_board _ -> (
        match port_raw with
        | "all" -> Ok Out_all
        | "post_published" -> Ok Out_board_post_published
        | "comment_published" -> Ok Out_board_comment_published
        | "upvoted" -> Ok Out_board_upvoted
        | other ->
            Error (Printf.sprintf "board does not expose out.%s" other))
    | Mod_schedule _ -> (
        match port_raw with
        | "all" -> Ok Out_all
        | "tick" -> Ok Out_schedule_tick
        | other ->
            Error (Printf.sprintf "schedule does not expose out.%s" other))
    | Mod_addon _ -> (
        if String.equal port_raw "all" then
          Ok Out_all
        else
          match strip_prefix ~prefix:"action_completed:" port_raw with
          | Some act_id ->
              Result.map
                (fun id -> Out_addon_action_completed id)
                (validate_plain_ident ~context:"addon action_id" act_id)
          | None -> (
              match strip_prefix ~prefix:exact_prefix port_raw with
              | Some output_id ->
                  Result.map
                    (fun id -> Out_addon_exact id)
                    (validate_plain_ident ~context:"addon exact output" output_id)
              | None ->
                  Result.map
                    (fun id -> Out_addon_output id)
                    (validate_plain_ident ~context:"addon output_id" port_raw)))
    | Mod_tool _ -> (
        match port_raw with
        | "all" -> Ok Out_all
        | "called" -> Ok Out_tool_called
        | "succeeded" -> Ok Out_tool_succeeded
        | "failed" -> Ok Out_tool_failed
        | other -> Error (Printf.sprintf "tool does not expose out.%s" other))
    | Mod_utility _ -> (
        if String.equal port_raw "fire" then
          Ok Out_utility_fire
        else
          match strip_prefix ~prefix:"branch:" port_raw with
          | Some br ->
              Result.map
                (fun id -> Out_switch_branch id)
                (validate_plain_ident ~context:"switch branch" br)
          | None ->
              Error
                (Printf.sprintf
                   "utility does not expose out.%s (expected fire or branch:<name>)"
                   port_raw))
    | Mod_walk _ -> (
        match port_raw with
        | "answered" -> Ok Out_walk_answered
        | "blocked" -> Ok Out_walk_blocked
        | "failed" -> Ok Out_walk_failed
        | other ->
            Error
              (Printf.sprintf
                 "walk only exposes out.answered, out.blocked and out.failed, got out.%s"
                 other))

let keeper_in_ports got =
  Printf.sprintf
    "keeper only exposes in.inbox, in.connector_turn, in.connector_reply and \
     in.tool_run, got in.%s"
    got

let parse_in_port_for_target target port_raw =
  if String_util.is_blank port_raw then
    Error "input port must not be blank"
  else if has_whitespace port_raw then
    Error (Printf.sprintf "input port '%s' must not contain whitespace" port_raw)
  else
    match target with
    | Mod_keeper _ -> (
        match port_raw with
        | "inbox" -> Ok In_keeper_inbox
        | "connector_turn" -> Ok In_connector_turn
        | "connector_reply" -> Ok In_connector_reply
        | "tool_run" -> Ok In_tool_run
        | other -> Error (keeper_in_ports other))
    | Mod_group _ -> (
        match port_raw with
        | "dispatch_one" -> Ok In_group_dispatch_one
        | "route_owner" -> Ok In_group_route_owner
        | "broadcast" -> Ok In_group_broadcast
        | other -> (
            match strip_prefix ~prefix:"quorum:" other with
            | Some raw_k ->
                Result.map
                  (fun k -> In_group_quorum k)
                  (parse_strict_positive_int raw_k)
            | None ->
                Error (Printf.sprintf "group does not expose in.%s" other)))
    | Mod_panel _ -> (
        match port_raw with
        | "deliberate" -> Ok In_panel_deliberate
        | other ->
            Error
              (Printf.sprintf "panel only exposes in.deliberate, got in.%s"
                 other))
    | Mod_addon _ -> (
        if String.equal port_raw "refresh" then
          Ok In_addon_refresh
        else
          match strip_prefix ~prefix:"act:" port_raw with
          | Some act_id ->
              Result.map
                (fun id -> In_addon_act id)
                (validate_plain_ident ~context:"addon action_id" act_id)
          | None ->
              Error
                (Printf.sprintf
                   "addon only exposes in.refresh and in.act:<action_id>, got in.%s"
                   port_raw))
    | Mod_utility _ -> (
        if String.equal port_raw "trigger" then
          Ok In_utility_trigger
        else
          Error
            (Printf.sprintf "utility only exposes in.trigger, got in.%s"
               port_raw))
    | Mod_walk _ -> (
        match port_raw with
        | "run" -> Ok In_walk_run
        | other ->
            Error (Printf.sprintf "walk only exposes in.run, got in.%s" other))
    | ( Mod_goal _
      | Mod_tasks
      | Mod_verifier
      | Mod_board _
      | Mod_schedule _
      | Mod_tool _ ) as src ->
        Error
          (Printf.sprintf "%s is output-only and has no In jacks"
             (module_addr_to_string src))

let out_jack_to_string (j : out_jack) =
  Printf.sprintf "%s.out.%s"
    (module_addr_to_string j.owner)
    (out_port_to_string j.port)

let parse_out_jack raw =
  Result.bind (split_jack ~marker:".out." raw)
    (fun (mod_raw, port_raw) ->
      Result.bind (parse_module_addr mod_raw) (fun owner ->
          Result.map
            (fun port -> { owner; port })
            (parse_out_port_for_owner owner port_raw)))

let in_jack_to_string (j : in_jack) =
  Printf.sprintf "%s.in.%s"
    (module_addr_to_string j.target)
    (in_port_to_string j.port)

let parse_in_jack raw =
  Result.bind (split_jack ~marker:".in." raw)
    (fun (mod_raw, port_raw) ->
      Result.bind (parse_module_addr mod_raw) (fun target ->
          Result.map
            (fun port -> { target; port })
            (parse_in_port_for_target target port_raw)))

type jack_error =
  | Empty_identifier of { context : string }
  | Invalid_identifier of { context : string; value : string; reason : string }
  | Incompatible_module_port of { module_addr : string; detail : string }
  | Invalid_quorum of { required : int }
  | Undeclared_utility of { utility_id : string }
  | Undeclared_switch_branch of { utility_id : string; branch : string }
  | Undeclared_walk of { walk_id : string }
  | Disjoint_payload_refs of {
      out_jack : string;
      in_jack : string;
      detail : string;
    }

let jack_error_to_string = function
  | Empty_identifier { context } ->
      Printf.sprintf "%s must not be empty" context
  | Invalid_identifier { context; value; reason } ->
      Printf.sprintf "invalid %s '%s': %s" context value reason
  | Incompatible_module_port { module_addr; detail } ->
      Printf.sprintf "incompatible port on %s: %s" module_addr detail
  | Invalid_quorum { required } ->
      Printf.sprintf "group quorum must be >= 1, got %d" required
  | Undeclared_utility { utility_id } ->
      Printf.sprintf "undeclared utility '%s'" utility_id
  | Undeclared_switch_branch { utility_id; branch } ->
      Printf.sprintf "utility '%s' has no switch branch '%s'" utility_id branch
  | Undeclared_walk { walk_id } ->
      Printf.sprintf "undeclared walk '%s'" walk_id
  | Disjoint_payload_refs { out_jack; in_jack; detail } ->
      Printf.sprintf "disjoint payload refs for %s -> %s: %s" out_jack in_jack
        detail

let validate_plain_ident_err ~context raw =
  if String_util.is_blank raw then
    [ Empty_identifier { context } ]
  else if has_whitespace raw then
    [
      Invalid_identifier
        { context; value = raw; reason = "must not contain whitespace" };
    ]
  else if contains_char '.' raw then
    [
      Invalid_identifier
        { context; value = raw; reason = "must not contain '.'" };
    ]
  else
    []

(* A package has no module address yet. The port names in its preview and
   those in an installed jack have the same grammar. *)
let addon_output output_id =
  match validate_plain_ident_err ~context:"addon output_id" output_id with
  | _ :: _ as errors -> Error (`Invalid errors)
  | [] when String.equal output_id "all" ->
      Error (`Reserved "addon output_id 'all' is reserved; use Out_all")
  | [] when String.starts_with ~prefix:"action_completed:" output_id ->
      Error (`Reserved
        (Printf.sprintf
           "addon output_id '%s' is reserved; use Out_addon_action_completed"
           output_id))
  | [] when String.starts_with ~prefix:exact_prefix output_id ->
      Error (`Reserved
        (Printf.sprintf "addon output_id '%s' is reserved; use Out_addon_exact"
           output_id))
  | [] -> Ok (Out_addon_output output_id)

let addon_output_port name = Result.to_option (addon_output name)

let addon_exact_errors = validate_plain_ident_err ~context:"addon exact output"

let addon_exact_port name =
  match addon_exact_errors name with
  | [] -> Some (Out_addon_exact name)
  | _ :: _ -> None

let addon_action_errors = validate_plain_ident_err ~context:"addon action_id"

let addon_action_ports name =
  match addon_action_errors name with
  | [] -> Some (In_addon_act name, Out_addon_action_completed name)
  | _ :: _ -> None

let id_errors ~context id =
  if String_util.is_blank id then [ Empty_identifier { context } ]
  else if not (String.is_valid_utf_8 id) then
    [ Invalid_identifier { context; value = id; reason = "invalid UTF-8" } ]
  else []

let component_errors ~context check value =
  match check value with
  | Ok _ -> []
  | Error _ when String_util.is_blank value -> [ Empty_identifier { context } ]
  | Error reason -> [ Invalid_identifier { context; value; reason } ]

let validate_addr_idents = function
  | Mod_keeper name -> component_errors ~context:"keeper name" validate_keeper_name name
  | Mod_goal (Specific_goal gid) -> component_errors ~context:"goal id" goal_component gid
  | Mod_schedule id -> id_errors ~context:"schedule id" id
  | Mod_addon { run_id; installation_id } ->
      id_errors ~context:"addon run_id" run_id
      @ id_errors ~context:"addon installation_id" installation_id
  | Mod_tool name -> validate_plain_ident_err ~context:"tool name" name
  | Mod_group _
  | Mod_goal All_goals
  | Mod_tasks
  | Mod_verifier
  | Mod_panel _
  | Mod_board All_boards
  | Mod_board (Sub_board _)
  | Mod_utility _
  | Mod_walk _ ->
      []

let find_utility utilities uid =
  List.find_opt (fun (id, _kind) -> equal_slug id uid) utilities
  |> Option.map snd

let incompat addr detail =
  [ Incompatible_module_port { module_addr = module_addr_to_string addr; detail } ]

(* A walk resolves only in the patch that declares it ([[walks]]). *)
let undeclared_walk walks wid =
  if List.exists (equal_slug wid) walks then []
  else [ Undeclared_walk { walk_id = wid } ]

let validate_out_jack ?utilities ?(walks = []) (j : out_jack) =
  let addr_errs = validate_addr_idents j.owner in
  let port_s = out_port_to_string j.port in
  let port_errs =
    match j.owner with
    | Mod_keeper _ -> (
        match j.port with
        | Out_all
        | Out_turn_closed
        | Out_connector_message
        | Out_owner_mention
        | Out_connector_answer _
        | Out_tool_input _
        | Out_approval_requested
        | Out_approval_approved
        | Out_approval_rejected
        | Out_task_submitted
        | Out_task_created
        | Out_verdict_approved
        | Out_verdict_rejected
        | Out_verdict_stopped
        | Out_check_passed
        | Out_check_failed
        | Out_check_stopped
        | Out_check_invalid ->
            []
        | Out_task_claimed
        | Out_task_started
        | Out_task_done
        | Out_task_cancelled
        | Out_group_all_idle
        | Out_goal_phase_changed
        | Out_goal_executing
        | Out_goal_verifying
        | Out_goal_awaiting_confirmation
        | Out_goal_completed
        | Out_goal_blocked
        | Out_goal_paused
        | Out_goal_dropped
        | Out_goal_measured
        | Out_goal_criterion_reviewed
        | Out_panel_settled
        | Out_panel_degraded
        | Out_board_post_published
        | Out_board_comment_published
        | Out_board_upvoted
        | Out_schedule_tick
        | Out_addon_output _
        | Out_addon_exact _
        | Out_addon_action_completed _
        | Out_tool_called
        | Out_tool_succeeded
        | Out_tool_failed
        | Out_utility_fire
        | Out_switch_branch _
        | Out_walk_answered
        | Out_walk_blocked
        | Out_walk_failed ->
            incompat j.owner (Printf.sprintf "keeper does not expose out.%s" port_s))
    | Mod_group _ -> (
        match j.port with
        | Out_all
        | Out_task_submitted
        | Out_task_created
        | Out_verdict_approved
        | Out_verdict_rejected
        | Out_verdict_stopped
        | Out_turn_closed
        | Out_approval_requested
        | Out_approval_approved
        | Out_approval_rejected
        | Out_group_all_idle
        | Out_check_passed
        | Out_check_failed
        | Out_check_stopped
        | Out_check_invalid ->
            []
        | Out_task_claimed
        | Out_task_started
        | Out_task_done
        | Out_task_cancelled
        | Out_goal_phase_changed
        | Out_goal_executing
        | Out_goal_verifying
        | Out_goal_awaiting_confirmation
        | Out_goal_completed
        | Out_goal_blocked
        | Out_goal_paused
        | Out_goal_dropped
        | Out_goal_measured
        | Out_goal_criterion_reviewed
        | Out_panel_settled
        | Out_panel_degraded
        | Out_board_post_published
        | Out_board_comment_published
        | Out_board_upvoted
        | Out_schedule_tick
        | Out_addon_output _
        | Out_addon_exact _
        | Out_addon_action_completed _
        | Out_tool_called
        | Out_tool_succeeded
        | Out_tool_failed
        | Out_utility_fire
        | Out_switch_branch _
        | Out_walk_answered
        | Out_walk_blocked
        | Out_connector_message
        | Out_owner_mention
        | Out_connector_answer _
        | Out_tool_input _
        | Out_walk_failed ->
            incompat j.owner (Printf.sprintf "group does not expose out.%s" port_s))
    | Mod_goal _ -> (
        match j.port with
        | Out_all
        | Out_goal_phase_changed
        | Out_goal_executing
        | Out_goal_verifying
        | Out_goal_awaiting_confirmation
        | Out_goal_completed
        | Out_goal_blocked
        | Out_goal_paused
        | Out_goal_dropped
        | Out_goal_measured
        | Out_goal_criterion_reviewed ->
            []
        | Out_turn_closed
        | Out_approval_requested
        | Out_approval_approved
        | Out_approval_rejected
        | Out_task_submitted
        | Out_task_created
        | Out_task_claimed
        | Out_task_started
        | Out_task_done
        | Out_task_cancelled
        | Out_verdict_approved
        | Out_verdict_rejected
        | Out_verdict_stopped
        | Out_group_all_idle
        | Out_panel_settled
        | Out_panel_degraded
        | Out_board_post_published
        | Out_board_comment_published
        | Out_board_upvoted
        | Out_schedule_tick
        | Out_addon_output _
        | Out_addon_exact _
        | Out_addon_action_completed _
        | Out_tool_called
        | Out_tool_succeeded
        | Out_tool_failed
        | Out_utility_fire
        | Out_switch_branch _
        | Out_walk_answered
        | Out_walk_blocked
        | Out_connector_message
        | Out_owner_mention
        | Out_connector_answer _
        | Out_tool_input _
        | Out_walk_failed
        | Out_check_passed
        | Out_check_failed
        | Out_check_stopped
        | Out_check_invalid ->
            incompat j.owner (Printf.sprintf "goal does not expose out.%s" port_s))
    | Mod_tasks -> (
        match j.port with
        | Out_all
        | Out_task_submitted
        | Out_task_created
        | Out_task_claimed
        | Out_task_started
        | Out_task_done
        | Out_task_cancelled ->
            []
        | Out_turn_closed
        | Out_approval_requested
        | Out_approval_approved
        | Out_approval_rejected
        | Out_verdict_approved
        | Out_verdict_rejected
        | Out_verdict_stopped
        | Out_group_all_idle
        | Out_goal_phase_changed
        | Out_goal_executing
        | Out_goal_verifying
        | Out_goal_awaiting_confirmation
        | Out_goal_completed
        | Out_goal_blocked
        | Out_goal_paused
        | Out_goal_dropped
        | Out_goal_measured
        | Out_goal_criterion_reviewed
        | Out_panel_settled
        | Out_panel_degraded
        | Out_board_post_published
        | Out_board_comment_published
        | Out_board_upvoted
        | Out_schedule_tick
        | Out_addon_output _
        | Out_addon_exact _
        | Out_addon_action_completed _
        | Out_tool_called
        | Out_tool_succeeded
        | Out_tool_failed
        | Out_utility_fire
        | Out_switch_branch _
        | Out_walk_answered
        | Out_walk_blocked
        | Out_connector_message
        | Out_owner_mention
        | Out_connector_answer _
        | Out_tool_input _
        | Out_walk_failed
        | Out_check_passed
        | Out_check_failed
        | Out_check_stopped
        | Out_check_invalid ->
            incompat j.owner
              (Printf.sprintf "domain:tasks does not expose out.%s" port_s))
    | Mod_verifier -> (
        match j.port with
        | Out_all | Out_verdict_approved | Out_verdict_rejected
        | Out_verdict_stopped ->
            []
        | Out_turn_closed
        | Out_approval_requested
        | Out_approval_approved
        | Out_approval_rejected
        | Out_task_submitted
        | Out_task_created
        | Out_task_claimed
        | Out_task_started
        | Out_task_done
        | Out_task_cancelled
        | Out_group_all_idle
        | Out_goal_phase_changed
        | Out_goal_executing
        | Out_goal_verifying
        | Out_goal_awaiting_confirmation
        | Out_goal_completed
        | Out_goal_blocked
        | Out_goal_paused
        | Out_goal_dropped
        | Out_goal_measured
        | Out_goal_criterion_reviewed
        | Out_panel_settled
        | Out_panel_degraded
        | Out_board_post_published
        | Out_board_comment_published
        | Out_board_upvoted
        | Out_schedule_tick
        | Out_addon_output _
        | Out_addon_exact _
        | Out_addon_action_completed _
        | Out_tool_called
        | Out_tool_succeeded
        | Out_tool_failed
        | Out_utility_fire
        | Out_switch_branch _
        | Out_walk_answered
        | Out_walk_blocked
        | Out_connector_message
        | Out_owner_mention
        | Out_connector_answer _
        | Out_tool_input _
        | Out_walk_failed
        | Out_check_passed
        | Out_check_failed
        | Out_check_stopped
        | Out_check_invalid ->
            incompat j.owner
              (Printf.sprintf "domain:verifier does not expose out.%s" port_s))
    | Mod_panel _ -> (
        match j.port with
        | Out_all | Out_panel_settled | Out_panel_degraded -> []
        | Out_turn_closed
        | Out_approval_requested
        | Out_approval_approved
        | Out_approval_rejected
        | Out_task_submitted
        | Out_task_created
        | Out_task_claimed
        | Out_task_started
        | Out_task_done
        | Out_task_cancelled
        | Out_verdict_approved
        | Out_verdict_rejected
        | Out_verdict_stopped
        | Out_group_all_idle
        | Out_goal_phase_changed
        | Out_goal_executing
        | Out_goal_verifying
        | Out_goal_awaiting_confirmation
        | Out_goal_completed
        | Out_goal_blocked
        | Out_goal_paused
        | Out_goal_dropped
        | Out_goal_measured
        | Out_goal_criterion_reviewed
        | Out_board_post_published
        | Out_board_comment_published
        | Out_board_upvoted
        | Out_schedule_tick
        | Out_addon_output _
        | Out_addon_exact _
        | Out_addon_action_completed _
        | Out_tool_called
        | Out_tool_succeeded
        | Out_tool_failed
        | Out_utility_fire
        | Out_switch_branch _
        | Out_walk_answered
        | Out_walk_blocked
        | Out_connector_message
        | Out_owner_mention
        | Out_connector_answer _
        | Out_tool_input _
        | Out_walk_failed
        | Out_check_passed
        | Out_check_failed
        | Out_check_stopped
        | Out_check_invalid ->
            incompat j.owner (Printf.sprintf "panel does not expose out.%s" port_s))
    | Mod_board _ -> (
        match j.port with
        | Out_all
        | Out_board_post_published
        | Out_board_comment_published
        | Out_board_upvoted ->
            []
        | Out_turn_closed
        | Out_approval_requested
        | Out_approval_approved
        | Out_approval_rejected
        | Out_task_submitted
        | Out_task_created
        | Out_task_claimed
        | Out_task_started
        | Out_task_done
        | Out_task_cancelled
        | Out_verdict_approved
        | Out_verdict_rejected
        | Out_verdict_stopped
        | Out_group_all_idle
        | Out_goal_phase_changed
        | Out_goal_executing
        | Out_goal_verifying
        | Out_goal_awaiting_confirmation
        | Out_goal_completed
        | Out_goal_blocked
        | Out_goal_paused
        | Out_goal_dropped
        | Out_goal_measured
        | Out_goal_criterion_reviewed
        | Out_panel_settled
        | Out_panel_degraded
        | Out_schedule_tick
        | Out_addon_output _
        | Out_addon_exact _
        | Out_addon_action_completed _
        | Out_tool_called
        | Out_tool_succeeded
        | Out_tool_failed
        | Out_utility_fire
        | Out_switch_branch _
        | Out_walk_answered
        | Out_walk_blocked
        | Out_connector_message
        | Out_owner_mention
        | Out_connector_answer _
        | Out_tool_input _
        | Out_walk_failed
        | Out_check_passed
        | Out_check_failed
        | Out_check_stopped
        | Out_check_invalid ->
            incompat j.owner (Printf.sprintf "board does not expose out.%s" port_s))
    | Mod_schedule _ -> (
        match j.port with
        | Out_all | Out_schedule_tick -> []
        | Out_turn_closed
        | Out_approval_requested
        | Out_approval_approved
        | Out_approval_rejected
        | Out_task_submitted
        | Out_task_created
        | Out_task_claimed
        | Out_task_started
        | Out_task_done
        | Out_task_cancelled
        | Out_verdict_approved
        | Out_verdict_rejected
        | Out_verdict_stopped
        | Out_group_all_idle
        | Out_goal_phase_changed
        | Out_goal_executing
        | Out_goal_verifying
        | Out_goal_awaiting_confirmation
        | Out_goal_completed
        | Out_goal_blocked
        | Out_goal_paused
        | Out_goal_dropped
        | Out_goal_measured
        | Out_goal_criterion_reviewed
        | Out_panel_settled
        | Out_panel_degraded
        | Out_board_post_published
        | Out_board_comment_published
        | Out_board_upvoted
        | Out_addon_output _
        | Out_addon_exact _
        | Out_addon_action_completed _
        | Out_tool_called
        | Out_tool_succeeded
        | Out_tool_failed
        | Out_utility_fire
        | Out_switch_branch _
        | Out_walk_answered
        | Out_walk_blocked
        | Out_connector_message
        | Out_owner_mention
        | Out_connector_answer _
        | Out_tool_input _
        | Out_walk_failed
        | Out_check_passed
        | Out_check_failed
        | Out_check_stopped
        | Out_check_invalid ->
            incompat j.owner (Printf.sprintf "schedule does not expose out.%s" port_s))
    | Mod_addon _ -> (
        match j.port with
        | Out_all -> []
        | Out_addon_output output_id -> (
            match addon_output output_id with
            | Error (`Invalid errors) -> errors
            | Error (`Reserved detail) -> incompat j.owner detail
            | Ok _ -> [])
        | Out_addon_exact output_id -> addon_exact_errors output_id
        | Out_addon_action_completed action_id -> addon_action_errors action_id
        | Out_turn_closed
        | Out_approval_requested
        | Out_approval_approved
        | Out_approval_rejected
        | Out_task_submitted
        | Out_task_created
        | Out_task_claimed
        | Out_task_started
        | Out_task_done
        | Out_task_cancelled
        | Out_verdict_approved
        | Out_verdict_rejected
        | Out_verdict_stopped
        | Out_group_all_idle
        | Out_goal_phase_changed
        | Out_goal_executing
        | Out_goal_verifying
        | Out_goal_awaiting_confirmation
        | Out_goal_completed
        | Out_goal_blocked
        | Out_goal_paused
        | Out_goal_dropped
        | Out_goal_measured
        | Out_goal_criterion_reviewed
        | Out_panel_settled
        | Out_panel_degraded
        | Out_board_post_published
        | Out_board_comment_published
        | Out_board_upvoted
        | Out_schedule_tick
        | Out_tool_called
        | Out_tool_succeeded
        | Out_tool_failed
        | Out_utility_fire
        | Out_switch_branch _
        | Out_walk_answered
        | Out_walk_blocked
        | Out_connector_message
        | Out_owner_mention
        | Out_connector_answer _
        | Out_tool_input _
        | Out_walk_failed
        | Out_check_passed
        | Out_check_failed
        | Out_check_stopped
        | Out_check_invalid ->
            incompat j.owner (Printf.sprintf "addon does not expose out.%s" port_s))
    | Mod_tool _ -> (
        match j.port with
        | Out_all | Out_tool_called | Out_tool_succeeded | Out_tool_failed -> []
        | Out_turn_closed
        | Out_approval_requested
        | Out_approval_approved
        | Out_approval_rejected
        | Out_task_submitted
        | Out_task_created
        | Out_task_claimed
        | Out_task_started
        | Out_task_done
        | Out_task_cancelled
        | Out_verdict_approved
        | Out_verdict_rejected
        | Out_verdict_stopped
        | Out_group_all_idle
        | Out_goal_phase_changed
        | Out_goal_executing
        | Out_goal_verifying
        | Out_goal_awaiting_confirmation
        | Out_goal_completed
        | Out_goal_blocked
        | Out_goal_paused
        | Out_goal_dropped
        | Out_goal_measured
        | Out_goal_criterion_reviewed
        | Out_panel_settled
        | Out_panel_degraded
        | Out_board_post_published
        | Out_board_comment_published
        | Out_board_upvoted
        | Out_schedule_tick
        | Out_addon_output _
        | Out_addon_exact _
        | Out_addon_action_completed _
        | Out_utility_fire
        | Out_switch_branch _
        | Out_walk_answered
        | Out_walk_blocked
        | Out_connector_message
        | Out_owner_mention
        | Out_connector_answer _
        | Out_tool_input _
        | Out_walk_failed
        | Out_check_passed
        | Out_check_failed
        | Out_check_stopped
        | Out_check_invalid ->
            incompat j.owner (Printf.sprintf "tool does not expose out.%s" port_s))
    | Mod_utility uid -> (
        match utilities with
        | None -> (
            match j.port with
            | Out_utility_fire -> []
            | Out_switch_branch br ->
                validate_plain_ident_err ~context:"switch branch" br
            | Out_all
            | Out_turn_closed
            | Out_approval_requested
            | Out_approval_approved
            | Out_approval_rejected
            | Out_task_submitted
            | Out_task_created
            | Out_task_claimed
            | Out_task_started
            | Out_task_done
            | Out_task_cancelled
            | Out_verdict_approved
            | Out_verdict_rejected
            | Out_verdict_stopped
            | Out_group_all_idle
            | Out_goal_phase_changed
            | Out_goal_executing
            | Out_goal_verifying
            | Out_goal_awaiting_confirmation
            | Out_goal_completed
            | Out_goal_blocked
            | Out_goal_paused
            | Out_goal_dropped
            | Out_goal_measured
            | Out_goal_criterion_reviewed
            | Out_panel_settled
            | Out_panel_degraded
            | Out_board_post_published
            | Out_board_comment_published
            | Out_board_upvoted
            | Out_schedule_tick
            | Out_addon_output _
            | Out_addon_exact _
            | Out_addon_action_completed _
            | Out_tool_called
            | Out_tool_succeeded
            | Out_tool_failed
            | Out_walk_answered
            | Out_walk_blocked
            | Out_connector_message
            | Out_owner_mention
            | Out_connector_answer _
            | Out_tool_input _
            | Out_walk_failed
            | Out_check_passed
            | Out_check_failed
            | Out_check_stopped
            | Out_check_invalid ->
                incompat j.owner
                  (Printf.sprintf "utility does not expose out.%s" port_s))
        | Some decls -> (
            match find_utility decls uid with
            | None -> [ Undeclared_utility { utility_id = uid } ]
            | Some (Util_gate | Util_panel_seat) -> (
                match j.port with
                | Out_utility_fire -> []
                | Out_all
                | Out_turn_closed
                | Out_approval_requested
                | Out_approval_approved
                | Out_approval_rejected
                | Out_task_submitted
                | Out_task_created
                | Out_task_claimed
                | Out_task_started
                | Out_task_done
                | Out_task_cancelled
                | Out_verdict_approved
                | Out_verdict_rejected
                | Out_verdict_stopped
                | Out_group_all_idle
                | Out_goal_phase_changed
                | Out_goal_executing
                | Out_goal_verifying
                | Out_goal_awaiting_confirmation
                | Out_goal_completed
                | Out_goal_blocked
                | Out_goal_paused
                | Out_goal_dropped
                | Out_goal_measured
                | Out_goal_criterion_reviewed
                | Out_panel_settled
                | Out_panel_degraded
                | Out_board_post_published
                | Out_board_comment_published
                | Out_board_upvoted
                | Out_schedule_tick
                | Out_addon_output _
                | Out_addon_exact _
                | Out_addon_action_completed _
                | Out_tool_called
                | Out_tool_succeeded
                | Out_tool_failed
                | Out_switch_branch _
                | Out_walk_answered
                | Out_walk_blocked
                | Out_connector_message
                | Out_owner_mention
                | Out_connector_answer _
                | Out_tool_input _
                | Out_walk_failed
                | Out_check_passed
                | Out_check_failed
                | Out_check_stopped
                | Out_check_invalid ->
                    incompat j.owner
                      (Printf.sprintf
                         "gate utility '%s' only exposes out.fire, got out.%s"
                         uid port_s))
            | Some (Util_switch branches) -> (
                match j.port with
                | Out_switch_branch br -> (
                    match
                      validate_plain_ident_err ~context:"switch branch" br
                    with
                    | _ :: _ as errs -> errs
                    | [] ->
                        if List.exists (String.equal br) branches then
                          []
                        else
                          [ Undeclared_switch_branch { utility_id = uid; branch = br } ])
                | Out_all
                | Out_turn_closed
                | Out_approval_requested
                | Out_approval_approved
                | Out_approval_rejected
                | Out_task_submitted
                | Out_task_created
                | Out_task_claimed
                | Out_task_started
                | Out_task_done
                | Out_task_cancelled
                | Out_verdict_approved
                | Out_verdict_rejected
                | Out_verdict_stopped
                | Out_group_all_idle
                | Out_goal_phase_changed
                | Out_goal_executing
                | Out_goal_verifying
                | Out_goal_awaiting_confirmation
                | Out_goal_completed
                | Out_goal_blocked
                | Out_goal_paused
                | Out_goal_dropped
                | Out_goal_measured
                | Out_goal_criterion_reviewed
                | Out_panel_settled
                | Out_panel_degraded
                | Out_board_post_published
                | Out_board_comment_published
                | Out_board_upvoted
                | Out_schedule_tick
                | Out_addon_output _
                | Out_addon_exact _
                | Out_addon_action_completed _
                | Out_tool_called
                | Out_tool_succeeded
                | Out_tool_failed
                | Out_utility_fire
                | Out_walk_answered
                | Out_walk_blocked
                | Out_connector_message
                | Out_owner_mention
                | Out_connector_answer _
                | Out_tool_input _
                | Out_walk_failed
                | Out_check_passed
                | Out_check_failed
                | Out_check_stopped
                | Out_check_invalid ->
                    incompat j.owner
                      (Printf.sprintf
                         "switch utility '%s' only exposes out.branch:<name>, got out.%s"
                         uid port_s))))
    | Mod_walk wid ->
        (match j.port with
        | Out_walk_answered | Out_walk_blocked | Out_walk_failed -> []
        | Out_all
        | Out_turn_closed
        | Out_connector_message
        | Out_owner_mention
        | Out_connector_answer _
        | Out_tool_input _
        | Out_approval_requested
        | Out_approval_approved
        | Out_approval_rejected
        | Out_task_submitted
        | Out_task_created
        | Out_task_claimed
        | Out_task_started
        | Out_task_done
        | Out_task_cancelled
        | Out_verdict_approved
        | Out_verdict_rejected
        | Out_verdict_stopped
        | Out_group_all_idle
        | Out_goal_phase_changed
        | Out_goal_executing
        | Out_goal_verifying
        | Out_goal_awaiting_confirmation
        | Out_goal_completed
        | Out_goal_blocked
        | Out_goal_paused
        | Out_goal_dropped
        | Out_goal_measured
        | Out_goal_criterion_reviewed
        | Out_panel_settled
        | Out_panel_degraded
        | Out_board_post_published
        | Out_board_comment_published
        | Out_board_upvoted
        | Out_schedule_tick
        | Out_addon_output _
        | Out_addon_exact _
        | Out_addon_action_completed _
        | Out_tool_called
        | Out_tool_succeeded
        | Out_tool_failed
        | Out_utility_fire
        | Out_switch_branch _
        | Out_check_passed
        | Out_check_failed
        | Out_check_stopped
        | Out_check_invalid ->
            incompat j.owner
              (Printf.sprintf
                 "walk only exposes out.answered, out.blocked and out.failed, got out.%s"
                 port_s))
        @ undeclared_walk walks wid
  in
  match addr_errs @ port_errs with
  | [] -> Ok ()
  | errs -> Error errs

let validate_in_jack ?utilities ?(walks = []) (j : in_jack) =
  let addr_errs = validate_addr_idents j.target in
  let port_s = in_port_to_string j.port in
  let port_errs =
    match j.target with
    | Mod_keeper _ -> (
        match j.port with
        | In_keeper_inbox | In_connector_turn | In_connector_reply | In_tool_run -> []
        | In_group_dispatch_one
        | In_group_route_owner
        | In_group_broadcast
        | In_group_quorum _
        | In_panel_deliberate
        | In_addon_refresh
        | In_addon_act _
        | In_utility_trigger
        | In_walk_run ->
            incompat j.target (keeper_in_ports port_s))
    | Mod_group _ -> (
        match j.port with
        | In_group_dispatch_one | In_group_route_owner | In_group_broadcast ->
            []
        | In_group_quorum k ->
            if k < 1 then [ Invalid_quorum { required = k } ] else []
        | In_keeper_inbox
        | In_panel_deliberate
        | In_addon_refresh
        | In_addon_act _
        | In_utility_trigger
        | In_connector_reply
        | In_tool_run
        | In_connector_turn
        | In_walk_run ->
            incompat j.target
              (Printf.sprintf "group does not expose in.%s" port_s))
    | Mod_panel _ -> (
        match j.port with
        | In_panel_deliberate -> []
        | In_keeper_inbox
        | In_group_dispatch_one
        | In_group_route_owner
        | In_group_broadcast
        | In_group_quorum _
        | In_addon_refresh
        | In_addon_act _
        | In_utility_trigger
        | In_connector_reply
        | In_tool_run
        | In_connector_turn
        | In_walk_run ->
            incompat j.target
              (Printf.sprintf "panel only exposes in.deliberate, got in.%s"
                 port_s))
    | Mod_addon _ -> (
        match j.port with
        | In_addon_refresh -> []
        | In_addon_act act_id -> addon_action_errors act_id
        | In_keeper_inbox
        | In_group_dispatch_one
        | In_group_route_owner
        | In_group_broadcast
        | In_group_quorum _
        | In_panel_deliberate
        | In_utility_trigger
        | In_connector_reply
        | In_tool_run
        | In_connector_turn
        | In_walk_run ->
            incompat j.target
              (Printf.sprintf
                 "addon only exposes in.refresh and in.act:<action_id>, got in.%s"
                 port_s))
    | Mod_utility uid -> (
        match utilities with
        | None -> (
            match j.port with
            | In_utility_trigger -> []
            | In_keeper_inbox
            | In_group_dispatch_one
            | In_group_route_owner
            | In_group_broadcast
            | In_group_quorum _
            | In_panel_deliberate
            | In_addon_refresh
            | In_addon_act _
            | In_connector_reply
            | In_tool_run
            | In_connector_turn
            | In_walk_run ->
                incompat j.target
                  (Printf.sprintf "utility does not expose in.%s" port_s))
        | Some decls -> (
            match find_utility decls uid with
            | None -> [ Undeclared_utility { utility_id = uid } ]
            | Some (Util_gate | Util_switch _ | Util_panel_seat) -> (
                match j.port with
                | In_utility_trigger -> []
                | In_keeper_inbox
                | In_group_dispatch_one
                | In_group_route_owner
                | In_group_broadcast
                | In_group_quorum _
                | In_panel_deliberate
                | In_addon_refresh
                | In_addon_act _
                | In_connector_reply
                | In_tool_run
                | In_connector_turn
                | In_walk_run ->
                    incompat j.target
                      (Printf.sprintf
                         "gate/switch utility '%s' only exposes in.trigger, got in.%s"
                         uid port_s))))
    | Mod_walk wid ->
        (match j.port with
        | In_walk_run -> []
        | In_keeper_inbox
        | In_group_dispatch_one
        | In_group_route_owner
        | In_group_broadcast
        | In_group_quorum _
        | In_panel_deliberate
        | In_addon_refresh
        | In_addon_act _
        | In_utility_trigger
        | In_connector_turn
        | In_connector_reply
        | In_tool_run ->
            incompat j.target
              (Printf.sprintf "walk only exposes in.run, got in.%s" port_s))
        @ undeclared_walk walks wid
    | Mod_goal _
    | Mod_tasks
    | Mod_verifier
    | Mod_board _
    | Mod_schedule _
    | Mod_tool _ ->
        incompat j.target "module is output-only and has no In jacks"
  in
  match addr_errs @ port_errs with
  | [] -> Ok ()
  | errs -> Error errs

let format_ref_kinds = function
  | [] -> "none"
  | kinds ->
      kinds |> List.map payload_ref_kind_to_string |> String.concat ", "

let requires_keeper_inbox (jack : out_jack) =
  Option.is_some (schedule_id_of_module_addr jack.owner)

let is_keeper_inbox (jack : in_jack) =
  match jack.target with
  | Mod_keeper _ -> equal_in_port jack.port In_keeper_inbox
  | Mod_group _ | Mod_goal _ | Mod_tasks | Mod_verifier | Mod_panel _
  | Mod_board _ | Mod_schedule _ | Mod_addon _ | Mod_tool _ | Mod_utility _
  | Mod_walk _ -> false

let addon_installation_id = function
  | Mod_addon { installation_id; _ } -> Some installation_id
  | Mod_group _ | Mod_goal _ | Mod_tasks | Mod_verifier | Mod_panel _
  | Mod_board _ | Mod_schedule _ | Mod_keeper _ | Mod_tool _ | Mod_utility _
  | Mod_walk _ -> None

let allows_steer (source : out_jack) (destination : in_jack) =
  match source.port with
  | Out_addon_output _ -> Option.is_some (addon_installation_id source.owner) && is_keeper_inbox destination
  | Out_all | Out_turn_closed | Out_approval_requested | Out_approval_approved
  | Out_approval_rejected | Out_task_submitted | Out_task_created
  | Out_task_claimed | Out_task_started | Out_task_done | Out_task_cancelled
  | Out_verdict_approved | Out_verdict_rejected | Out_verdict_stopped
  | Out_group_all_idle
  | Out_goal_phase_changed | Out_goal_executing | Out_goal_verifying
  | Out_goal_awaiting_confirmation | Out_goal_completed | Out_goal_blocked
  | Out_goal_paused | Out_goal_dropped | Out_goal_measured | Out_goal_criterion_reviewed
  | Out_panel_settled | Out_panel_degraded | Out_board_post_published
  | Out_board_comment_published | Out_board_upvoted | Out_schedule_tick
  | Out_addon_exact _ | Out_addon_action_completed _ | Out_tool_called
  | Out_tool_succeeded | Out_tool_failed | Out_utility_fire | Out_switch_branch _
  | Out_walk_answered | Out_walk_blocked | Out_walk_failed
  | Out_check_passed | Out_check_failed | Out_check_stopped
  | Out_check_invalid | Out_connector_message | Out_owner_mention
  | Out_connector_answer _ | Out_tool_input _ -> false

let exact_output_of_port = function
  | Out_addon_exact output_id -> Some output_id
  | Out_all | Out_turn_closed | Out_approval_requested | Out_approval_approved
  | Out_approval_rejected | Out_task_submitted | Out_task_created
  | Out_task_claimed | Out_task_started | Out_task_done | Out_task_cancelled
  | Out_verdict_approved | Out_verdict_rejected | Out_verdict_stopped
  | Out_group_all_idle
  | Out_goal_phase_changed | Out_goal_executing | Out_goal_verifying
  | Out_goal_awaiting_confirmation | Out_goal_completed | Out_goal_blocked
  | Out_goal_paused | Out_goal_dropped | Out_goal_measured | Out_goal_criterion_reviewed
  | Out_panel_settled | Out_panel_degraded | Out_board_post_published
  | Out_board_comment_published | Out_board_upvoted | Out_schedule_tick
  | Out_addon_output _ | Out_addon_action_completed _ | Out_tool_called
  | Out_tool_succeeded | Out_tool_failed | Out_utility_fire | Out_switch_branch _
  | Out_walk_answered | Out_walk_blocked | Out_walk_failed
  | Out_check_passed | Out_check_failed | Out_check_stopped
  | Out_check_invalid | Out_connector_message | Out_owner_mention
  | Out_connector_answer _ | Out_tool_input _ -> None

type path_source =
  | Connector_message_source
  | Connector_answer_source of slug option
  | Tool_input_source of slug option

let path_source_of_port = function
  | Out_connector_message -> Some Connector_message_source
  | Out_connector_answer { review } -> Some (Connector_answer_source review)
  | Out_tool_input { judge } -> Some (Tool_input_source judge)
  | Out_all | Out_turn_closed | Out_approval_requested
  | Out_approval_approved | Out_approval_rejected | Out_task_submitted
  | Out_task_created | Out_task_claimed | Out_task_started | Out_task_done
  | Out_task_cancelled | Out_verdict_approved | Out_verdict_rejected
  | Out_verdict_stopped | Out_group_all_idle | Out_goal_phase_changed
  | Out_goal_executing | Out_goal_verifying | Out_goal_awaiting_confirmation
  | Out_goal_completed | Out_goal_blocked | Out_goal_paused | Out_goal_dropped
  | Out_goal_measured
  | Out_goal_criterion_reviewed | Out_panel_settled | Out_panel_degraded
  | Out_board_post_published | Out_board_comment_published | Out_board_upvoted
  | Out_schedule_tick | Out_addon_output _ | Out_addon_exact _
  | Out_addon_action_completed _
  | Out_tool_called | Out_tool_succeeded | Out_tool_failed | Out_utility_fire
  | Out_switch_branch _ | Out_walk_answered | Out_walk_blocked
  | Out_walk_failed | Out_check_passed | Out_check_failed | Out_check_stopped
  | Out_check_invalid | Out_owner_mention ->
      None

let port_as_written port =
  match path_source_of_port port with
  | Some (Connector_answer_source (_ : slug option)) ->
      Out_connector_answer { review = None }
  | Some (Tool_input_source (_ : slug option)) -> Out_tool_input { judge = None }
  | Some Connector_message_source | None -> port

let connector_review (source : out_jack) =
  match path_source_of_port source.port with
  | Some (Connector_answer_source review) -> review
  | Some (Connector_message_source | Tool_input_source (_ : slug option)) | None -> None

let tool_judge (source : out_jack) =
  match path_source_of_port source.port with
  | Some (Tool_input_source judge) -> judge
  | Some (Connector_message_source | Connector_answer_source (_ : slug option))
  | None ->
      None

let is_connector_source port =
  match path_source_of_port port with
  | Some (Connector_message_source | Connector_answer_source (_ : slug option)) -> true
  | Some (Tool_input_source (_ : slug option)) | None -> false

let is_tool_source port =
  match path_source_of_port port with
  | Some (Tool_input_source (_ : slug option)) -> true
  | Some (Connector_message_source | Connector_answer_source (_ : slug option))
  | None ->
      false

let is_connector_target = function
  | In_connector_turn | In_connector_reply -> true
  | In_keeper_inbox | In_group_dispatch_one | In_group_route_owner
  | In_group_broadcast | In_group_quorum _ | In_panel_deliberate
  | In_addon_refresh | In_addon_act _ | In_utility_trigger | In_walk_run
  | In_tool_run ->
      false

let requires_channel_filter port = equal_out_port port Out_owner_mention

let followed_by_host port = Option.is_some (path_source_of_port port) || requires_channel_filter port

(* A colleague's post wakes the Keeper, and an observed post wakes an
   operator's Keeper only (RFC a-cable-brings-the-posts-that-call-the-owner
   D3). A tool call is read by a judge, and judges are an operator's. *)
let requires_operator_authority_out_port port =
  requires_channel_filter port || is_tool_source port

let with_connector_review (source : out_jack) (review : slug) =
  match path_source_of_port source.port with
  | Some (Connector_answer_source None) ->
      Ok { source with port = Out_connector_answer { review = Some review } }
  | Some (Connector_answer_source (Some named)) ->
      Error (Printf.sprintf "the cable already names the reviewer '%s'" named)
  | Some (Connector_message_source | Tool_input_source (_ : slug option)) | None ->
      Error
        (Printf.sprintf
           "review names a walk only on a cable from out.connector_answer, not \
            out.%s"
           (out_port_to_string source.port))

let with_tool_judge (source : out_jack) (judge : slug) =
  match path_source_of_port source.port with
  | Some (Tool_input_source None) ->
      Ok { source with port = Out_tool_input { judge = Some judge } }
  | Some (Tool_input_source (Some named)) ->
      Error (Printf.sprintf "the cable already names the judge '%s'" named)
  | Some (Connector_message_source | Connector_answer_source (_ : slug option))
  | None ->
      Error
        (Printf.sprintf
           "judge names a judge only on a cable from out.tool_input, not out.%s"
           (out_port_to_string source.port))

let validate_cable_payload_refs (from_jack : out_jack) (to_jack : in_jack) =
  if requires_keeper_inbox from_jack && not (is_keeper_inbox to_jack) then
    Error (Incompatible_module_port
      { module_addr = module_addr_to_string from_jack.owner;
        detail = "connect a schedule output directly to its Keeper's inbox" })
  else if requires_channel_filter from_jack.port then
    (* The answer leaves through the app that received the post. *)
    if is_keeper_inbox to_jack && equal_module_addr from_jack.owner to_jack.target
    then Ok ()
    else
      Error (Incompatible_module_port
        { module_addr = module_addr_to_string from_jack.owner;
          detail = "connect out.owner_mention to the inbox of the same Keeper" })
  else if
    (* No event of the engine runs down the cable of a connector path or of a
       tool call, so no payload reaches its end. The host follows the cable
       itself, and the wiring laws judge where it may go. *)
    Option.is_some (path_source_of_port from_jack.port)
  then Ok ()
  else
  let produced = produced_ref_kinds from_jack.port in
  let has_kind k = List.exists (equal_payload_ref_kind k) produced in
  match required_refs_of_in_port to_jack.port with
  | Req_any -> Ok ()
  | Req_all_of required -> (
      let missing = List.filter (fun k -> not (has_kind k)) required in
      match missing with
      | [] -> Ok ()
      | _ :: _ ->
          Error
            (Disjoint_payload_refs
               {
                 out_jack = out_jack_to_string from_jack;
                 in_jack = in_jack_to_string to_jack;
                 detail =
                   Printf.sprintf
                     "missing required ref kind(s) [%s] (produced: [%s])"
                     (format_ref_kinds missing)
                     (format_ref_kinds produced);
               }))
  | Req_at_least_one_of allowed ->
      if List.exists has_kind allowed then
        Ok ()
      else
        Error
          (Disjoint_payload_refs
             {
               out_jack = out_jack_to_string from_jack;
               in_jack = in_jack_to_string to_jack;
               detail =
                 Printf.sprintf
                   "target requires at least one payload ref from [%s] (produced: [%s])"
                   (format_ref_kinds allowed)
                   (format_ref_kinds produced);
             })

(* ------------------------------------------------------------------------- *)
(* Deterministic Tarjan SCC turnless-cycle validator                         *)
(* ------------------------------------------------------------------------- *)

(* The path that names a cycle starts at its least node. *)
type turnless_node =
  | Turnless_addon of { run_id : string; installation_id : string }
  | Turnless_panel of { patch_id : string; preset : slug }
  | Turnless_utility of { patch_id : string; utility_id : slug }
  | Turnless_walk of { patch_id : string; walk_id : slug }
[@@deriving eq, ord]

let turnless_node_label ~multi_patch =
  let local patch_id id =
    if multi_patch && not (String_util.is_blank patch_id) then patch_id ^ "/" ^ id
    else id
  in
  function
  | Turnless_utility { patch_id; utility_id } -> "utility:" ^ local patch_id utility_id
  | Turnless_addon { run_id; installation_id } ->
      module_addr_to_string (Mod_addon { run_id; installation_id })
  | Turnless_panel { patch_id; preset } -> "panel:" ^ local patch_id preset
  | Turnless_walk { patch_id; walk_id } -> "walk:" ^ local patch_id walk_id

module Turnless_key = struct
  type t = turnless_node

  let compare = compare_turnless_node
end

module Turnless_map = Map.Make (Turnless_key)
module Turnless_set = Set.Make (Turnless_key)

let turnless_node_of_addr ~patch_id = function
  | Mod_utility uid -> Some (Turnless_utility { patch_id; utility_id = uid })
  | Mod_addon { run_id; installation_id } ->
      Some (Turnless_addon { run_id; installation_id })
  | Mod_panel preset -> Some (Turnless_panel { patch_id; preset })
  | Mod_walk wid -> Some (Turnless_walk { patch_id; walk_id = wid })
  | Mod_keeper _
  | Mod_group _
  | Mod_goal _
  | Mod_tasks
  | Mod_verifier
  | Mod_board _
  | Mod_schedule _
  | Mod_tool _ ->
      None

let bfs_witness_cycle ~scc_set ~neighbors_of start =
  let q : turnless_node Queue.t = Queue.create () in
  let parents : turnless_node Turnless_map.t ref = ref Turnless_map.empty in
  let direct_self = ref false in
  List.iter
    (fun w ->
      if Turnless_set.mem w scc_set then
        if equal_turnless_node w start then
          direct_self := true
        else if not (Turnless_map.mem w !parents) then (
          parents := Turnless_map.add w start !parents;
          Queue.push w q))
    (neighbors_of start);
  if !direct_self then
    [ start; start ]
  else
    let rec reconstruct acc node =
      if equal_turnless_node node start then
        start :: acc
      else
        match Turnless_map.find_opt node !parents with
        | None -> start :: acc
        | Some prev -> reconstruct (node :: acc) prev
    in
    let rec loop () =
      match Queue.take_opt q with
      | None -> [ start; start ]
      | Some cur -> (
          let hit =
            List.exists
              (fun w -> equal_turnless_node w start)
              (neighbors_of cur)
          in
          if hit then
            reconstruct [ cur; start ]
              (Option.value
                 (Turnless_map.find_opt cur !parents)
                 ~default:start)
          else (
            List.iter
              (fun w ->
                if
                  Turnless_set.mem w scc_set
                  && (not (equal_turnless_node w start))
                  && not (Turnless_map.mem w !parents)
                then (
                  parents := Turnless_map.add w cur !parents;
                  Queue.push w q))
              (neighbors_of cur);
            loop ()))
    in
    loop ()

type cycle_error =
  | Combinational_utility_cycle of {
      patch_ids : string list;
      path : string list;
    }
  | Turnless_async_cycle of {
      patch_ids : string list;
      path : string list;
    }
[@@deriving ord]

let quoted_patch_ids patch_ids =
  patch_ids |> List.map (Printf.sprintf "'%s'") |> String.concat ", "

let cycle_error_to_string = function
  | Combinational_utility_cycle { patch_ids; path } ->
      Printf.sprintf "combinational utility cycle in patch(es) %s: %s"
        (quoted_patch_ids patch_ids)
        (String.concat " -> " path)
  | Turnless_async_cycle { patch_ids; path } ->
      let ids_s = quoted_patch_ids patch_ids in
      Printf.sprintf
        "turnless async cycle across patch(es) %s (add-ons, panels and walks only, no Keeper turn on it): %s"
        ids_s (String.concat " -> " path)

type patch_edges = {
  patch_id : string;
  edges : (module_addr * module_addr) list;
}

let validate_turnless_cycles entries =
  let multi_patch = List.length entries > 1 in
  let nodes = ref Turnless_set.empty in
  let adj : (turnless_node * string) list Turnless_map.t ref =
    ref Turnless_map.empty
  in
  List.iter
    (fun (entry : patch_edges) ->
      List.iter
        (fun (src_addr, dst_addr) ->
          match
            ( turnless_node_of_addr ~patch_id:entry.patch_id src_addr,
              turnless_node_of_addr ~patch_id:entry.patch_id dst_addr )
          with
          | Some src, Some dst ->
              nodes := Turnless_set.add src (Turnless_set.add dst !nodes);
              let prev =
                Option.value (Turnless_map.find_opt src !adj) ~default:[]
              in
              adj := Turnless_map.add src ((dst, entry.patch_id) :: prev) !adj
          | Some _, None | None, Some _ | None, None -> ())
        entry.edges)
    entries;
  let neighbors_of v =
    match Turnless_map.find_opt v !adj with
    | None -> []
    | Some es -> es |> List.map fst |> List.sort_uniq Turnless_key.compare
  in
  let next_idx = ref 0 in
  let index_map : int Turnless_map.t ref = ref Turnless_map.empty in
  let lowlink_map : int Turnless_map.t ref = ref Turnless_map.empty in
  let on_stack = ref Turnless_set.empty in
  let stack = ref [] in
  let raw_sccs = ref [] in
  let rec strongconnect v =
    let idx = !next_idx in
    incr next_idx;
    index_map := Turnless_map.add v idx !index_map;
    lowlink_map := Turnless_map.add v idx !lowlink_map;
    stack := v :: !stack;
    on_stack := Turnless_set.add v !on_stack;
    List.iter
      (fun w ->
        match Turnless_map.find_opt w !index_map with
        | None ->
            strongconnect w;
            let lv = Turnless_map.find v !lowlink_map in
            let lw = Turnless_map.find w !lowlink_map in
            if lw < lv then lowlink_map := Turnless_map.add v lw !lowlink_map
        | Some w_idx ->
            if Turnless_set.mem w !on_stack then
              let lv = Turnless_map.find v !lowlink_map in
              if w_idx < lv then
                lowlink_map := Turnless_map.add v w_idx !lowlink_map)
      (neighbors_of v);
    if Int.equal (Turnless_map.find v !lowlink_map) idx then (
      let rec pop acc =
        match !stack with
        | [] -> acc
        | w :: rest ->
            stack := rest;
            on_stack := Turnless_set.remove w !on_stack;
            let acc' = w :: acc in
            if equal_turnless_node w v then acc' else pop acc'
      in
      let comp = List.sort Turnless_key.compare (pop []) in
      raw_sccs := comp :: !raw_sccs)
  in
  Turnless_set.iter
    (fun v -> if not (Turnless_map.mem v !index_map) then strongconnect v)
    !nodes;
  let classify = function
    | [] -> None
    | [ u ] ->
        if List.exists (equal_turnless_node u) (neighbors_of u) then (
          let pids =
            match Turnless_map.find_opt u !adj with
            | None -> []
            | Some es ->
                es
                |> List.filter_map (fun (dst, pid) ->
                       if equal_turnless_node dst u then Some pid else None)
                |> List.sort_uniq String.compare
          in
          let path =
            List.map (turnless_node_label ~multi_patch) [ u; u ]
          in
          match u with
          | Turnless_utility _ ->
              Some (Combinational_utility_cycle { patch_ids = pids; path })
          | Turnless_addon _ | Turnless_panel _ | Turnless_walk _ ->
              Some (Turnless_async_cycle { patch_ids = pids; path }))
        else
          None
    | (start :: _ :: _) as scc ->
        let scc_set = Turnless_set.of_list scc in
        let pids =
          List.concat_map
            (fun u ->
              match Turnless_map.find_opt u !adj with
              | None -> []
              | Some es ->
                  List.filter_map
                    (fun (dst, pid) ->
                      if Turnless_set.mem dst scc_set then Some pid else None)
                    es)
            scc
          |> List.sort_uniq String.compare
        in
        let witness = bfs_witness_cycle ~scc_set ~neighbors_of start in
        let has_async =
          List.exists
            (function
              | Turnless_addon _ | Turnless_panel _ | Turnless_walk _ -> true
              | Turnless_utility _ -> false)
            witness
        in
        let path = List.map (turnless_node_label ~multi_patch) witness in
        if has_async then
          Some (Turnless_async_cycle { patch_ids = pids; path })
        else
          Some (Combinational_utility_cycle { patch_ids = pids; path })
  in
  match !raw_sccs |> List.filter_map classify |> List.sort compare_cycle_error with
  | [] -> Ok ()
  | errs -> Error errs
