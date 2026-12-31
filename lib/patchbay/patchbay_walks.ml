module FC = Patchbay_first_class
module Laws = Patch_walk_laws

type walk = {
  id : FC.slug;
  keeper : string;
  tools : Laws.walk_tool list;
  memory : Laws.memory_mode;
  review : FC.slug option;
  sites : Url_host.t list;
  runtime : string option;
  instructions : string;
}

(* The walk store and the patch reader share the codec in [Patch_walk_names]. *)
let walk_tool_name = Patch_walk_names.walk_tool_name
let walk_tool_of_name = Patch_walk_names.walk_tool_of_name

let memory_name = Patch_walk_names.memory_name
let memory_of_name = Patch_walk_names.memory_of_name

let all_tool_names = List.map walk_tool_name Laws.all_walk_tools

let site_tool_names =
  List.map walk_tool_name (List.filter Laws.opens_sites Laws.all_walk_tools)
let all_memory_names = List.map memory_name Patch_walk_names.all_memory_modes

type parse_error =
  | Unknown_key of string
  | Duplicate_key of string
  | Missing_id
  | Missing_keeper
  | Not_a_string of { key : string; got : string }
  | Not_a_string_array of { key : string; got : string }
  | Invalid_id of string
  | Invalid_keeper of string
  | Unknown_tool of string
  | Duplicate_tool of string
  | Unknown_memory of string
  | Invalid_review of string
  | Invalid_site of string
  | Duplicate_site of string
  | Empty_runtime

let parse_error_to_string = function
  | Unknown_key key -> Printf.sprintf "unknown key '%s'" key
  | Duplicate_key key -> Printf.sprintf "duplicate key '%s'" key
  | Missing_id -> "missing required 'id'"
  | Missing_keeper -> "missing required 'keeper'"
  | Not_a_string { key; got } -> Printf.sprintf "%s must be a string, got %s" key got
  | Not_a_string_array { key; got } ->
      Printf.sprintf "%s must be an array of strings, got %s" key got
  | Invalid_id reason -> "id: " ^ reason
  | Invalid_keeper reason -> "keeper: " ^ reason
  | Unknown_tool name ->
      Printf.sprintf "tools: unknown walk tool '%s' (expected one of: %s)" name
        (String.concat ", " all_tool_names)
  | Duplicate_tool name -> Printf.sprintf "tools: '%s' is listed twice" name
  | Unknown_memory name ->
      Printf.sprintf "memory: unknown value '%s' (expected one of: %s)" name
        (String.concat ", " all_memory_names)
  | Invalid_review reason -> "review: " ^ reason
  | Invalid_site reason -> "sites: " ^ reason
  | Duplicate_site site -> Printf.sprintf "sites: '%s' is listed twice" site
  | Empty_runtime -> "runtime must name a model order, or be left out"

let expect_string ~key = function
  | Otoml.TomlString s -> Ok s
  | ( Otoml.TomlInteger _
    | Otoml.TomlFloat _
    | Otoml.TomlBoolean _
    | Otoml.TomlOffsetDateTime _
    | Otoml.TomlLocalDateTime _
    | Otoml.TomlLocalDate _
    | Otoml.TomlLocalTime _
    | Otoml.TomlArray _
    | Otoml.TomlTable _
    | Otoml.TomlInlineTable _
    | Otoml.TomlTableArray _ ) as other ->
      Error (Not_a_string { key; got = Otoml_strings.value_kind other })

let expect_strings ~key = function
  | Otoml.TomlArray items ->
      let rec loop idx acc = function
        | [] -> Ok (List.rev acc)
        | item :: rest -> (
            match expect_string ~key:(Printf.sprintf "%s[%d]" key idx) item with
            | Ok s -> loop (idx + 1) (s :: acc) rest
            | Error err -> Error err)
      in
      loop 0 [] items
  | ( Otoml.TomlString _
    | Otoml.TomlInteger _
    | Otoml.TomlFloat _
    | Otoml.TomlBoolean _
    | Otoml.TomlOffsetDateTime _
    | Otoml.TomlLocalDateTime _
    | Otoml.TomlLocalDate _
    | Otoml.TomlLocalTime _
    | Otoml.TomlTable _
    | Otoml.TomlInlineTable _
    | Otoml.TomlTableArray _ ) as other ->
      Error (Not_a_string_array { key; got = Otoml_strings.value_kind other })

let tools_of_names names =
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | name :: rest -> (
        match walk_tool_of_name name with
        | None -> Error (Unknown_tool name)
        | Some tool ->
            if List.exists (Laws.walk_tool_eqb tool) acc then
              Error (Duplicate_tool name)
            else loop (tool :: acc) rest)
  in
  loop [] names

let sites_of_names names =
  let open Result.Syntax in
  let rec loop acc = function
    | [] -> Ok (List.rev acc)
    | name :: rest ->
        let* site =
          Result.map_error (fun reason -> Invalid_site reason) (Url_host.of_name name)
        in
        if List.exists (Url_host.equal site) acc then
          Error (Duplicate_site (Url_host.to_string site))
        else loop (site :: acc) rest
  in
  loop [] names

(* The keys of one table as it was written. *)
type written = {
  w_id : string option;
  w_keeper : string option;
  w_tools : string list option;
  w_memory : string option;
  w_review : string option;
  w_sites : string list option;
  w_runtime : string option;
  w_instructions : string option;
}

let nothing_written =
  {
    w_id = None;
    w_keeper = None;
    w_tools = None;
    w_memory = None;
    w_review = None;
    w_sites = None;
    w_runtime = None;
    w_instructions = None;
  }

let read_key written (key, value) =
  let open Result.Syntax in
  let once before read =
    if Option.is_some before then Error (Duplicate_key key)
    else Result.map Option.some (read ~key value)
  in
  match key with
  | "id" ->
      let+ w_id = once written.w_id expect_string in
      { written with w_id }
  | "keeper" ->
      let+ w_keeper = once written.w_keeper expect_string in
      { written with w_keeper }
  | "tools" ->
      let+ w_tools = once written.w_tools expect_strings in
      { written with w_tools }
  | "memory" ->
      let+ w_memory = once written.w_memory expect_string in
      { written with w_memory }
  | "review" ->
      let+ w_review = once written.w_review expect_string in
      { written with w_review }
  | "sites" ->
      let+ w_sites = once written.w_sites expect_strings in
      { written with w_sites }
  | "runtime" ->
      let+ w_runtime = once written.w_runtime expect_string in
      { written with w_runtime }
  | "instructions" ->
      let+ w_instructions = once written.w_instructions expect_string in
      { written with w_instructions }
  | unknown -> Error (Unknown_key unknown)

let rec read_keys written = function
  | [] -> Ok written
  | entry :: rest ->
      Result.bind (read_key written entry) (fun written -> read_keys written rest)

let parse_walk entries =
  let open Result.Syntax in
  let* written = read_keys nothing_written entries in
  let* raw_id = Option.to_result ~none:Missing_id written.w_id in
  let* raw_keeper = Option.to_result ~none:Missing_keeper written.w_keeper in
  let* id =
    Result.map_error (fun reason -> Invalid_id reason) (FC.validate_slug raw_id)
  in
  let* keeper =
    Result.map_error (fun reason -> Invalid_keeper reason)
      (FC.validate_keeper_name raw_keeper)
  in
  let* tools = tools_of_names (Option.value written.w_tools ~default:[]) in
  let* memory =
    match written.w_memory with
    | None -> Ok Laws.Memory_none
    | Some name ->
        Option.to_result ~none:(Unknown_memory name) (memory_of_name name)
  in
  let* review =
    match written.w_review with
    | None -> Ok None
    | Some raw ->
        Result.map Option.some
          (Result.map_error (fun reason -> Invalid_review reason)
             (FC.validate_slug raw))
  in
  let* sites = sites_of_names (Option.value written.w_sites ~default:[]) in
  let+ runtime =
    match written.w_runtime with
    | None -> Ok None
    | Some name ->
        if String.equal (String.trim name) "" then Error Empty_runtime
        else Ok (Some name)
  in
  {
    id;
    keeper;
    tools;
    memory;
    review;
    sites;
    runtime;
    instructions = Option.value written.w_instructions ~default:"";
  }

(* TOML has no value for "none", so a walk without a reviewer has no
   [review] line, one that follows its host's models no [runtime] line, and
   one that opens nothing no [sites] line. *)
let to_toml ~quote walk =
  let review =
    match walk.review with
    | None -> ""
    | Some reviewer ->
        Printf.sprintf "review = %s\n" (quote (FC.slug_to_string reviewer))
  in
  let sites =
    match walk.sites with
    | [] -> ""
    | _ :: _ as sites ->
        Printf.sprintf "sites = [%s]\n"
          (String.concat ", "
             (List.map (fun site -> quote (Url_host.to_string site)) sites))
  in
  let runtime =
    match walk.runtime with
    | None -> ""
    | Some name -> Printf.sprintf "runtime = %s\n" (quote name)
  in
  Printf.sprintf
    "\n[[walks]]\nid = %s\nkeeper = %s\ntools = [%s]\nmemory = %s\n%s%s%sinstructions = %s\n"
    (quote (FC.slug_to_string walk.id))
    (quote walk.keeper)
    (String.concat ", "
       (List.map (fun tool -> quote (walk_tool_name tool)) walk.tools))
    (quote (memory_name walk.memory))
    review sites runtime
    (quote walk.instructions)

(* [digest_fields] writes each field after its length, so the two-field
   list of a reviewed walk never frames to the bytes of a walk's own
   fields. The list of a walk with sites or models starts with a text that is
   no slug, so it is neither of the two. *)
let declaration_hash walk =
  let own =
    Patch_walk_key.digest_fields
      (FC.slug_to_string walk.id :: walk.keeper :: walk.instructions
      :: memory_name walk.memory
      :: List.map walk_tool_name (Laws.run_tools walk.tools))
  in
  let reviewed =
    match walk.review with
    | None -> own
    | Some reviewer ->
        Patch_walk_key.digest_fields [ own; FC.slug_to_string reviewer ]
  in
  match (walk.sites, walk.runtime) with
  | [], None -> reviewed
  | sites, runtime ->
      Patch_walk_key.digest_fields
        ("sites, runtime" :: reviewed
        :: Option.value runtime ~default:""
        :: List.map Url_host.to_string sites)

type reviewer =
  | Not_reviewed
  | Reviewed_by of walk

let reviewer_named walks = function
  | None -> Ok Not_reviewed
  | Some id -> (
      match List.find_opt (fun (walk : walk) -> FC.equal_slug walk.id id) walks with
      | Some walk -> Ok (Reviewed_by walk)
      | None -> Error id)

let reviewer walks walk = reviewer_named walks walk.review

type connector_keeper = { connector_keeper : string; patch_id : string }

type law_walk = string * FC.slug

type refusal = (law_walk, connector_keeper) Laws.refusal

let equal_law_walk ((patch_a, walk_a) : law_walk) ((patch_b, walk_b) : law_walk) =
  String.equal patch_a patch_b && FC.equal_slug walk_a walk_b

(* The laws compare Keepers: the guests of one Keeper are the same guests in
   every patch. [patch_id] only says whose cable a refusal is about, and the
   laws never read it, so their answer over these values is their answer over
   the bare names. *)
let equal_connector_keeper (a : connector_keeper) (b : connector_keeper) =
  String.equal a.connector_keeper b.connector_keeper

(* A reviewer is a walk of the same patch, as every walk address resolves
   only in the patch that declares it. The walk's Keeper is named as the laws
   name the Keeper of a connector path, so a reviewer of connector answers is checked
   against the guests' Keeper. *)
let law_decl ~is_operator_keeper ~patch_id walk :
    (law_walk, connector_keeper) Laws.walk_decl =
  {
    Laws.wd_id = (patch_id, walk.id);
    wd_keeper = { connector_keeper = walk.keeper; patch_id };
    wd_host_is_operator = is_operator_keeper walk.keeper;
    wd_tools = walk.tools;
    wd_names_a_site = not (List.is_empty walk.sites);
    wd_memory = walk.memory;
    wd_review = Option.map (fun reviewer -> (patch_id, reviewer)) walk.review;
  }

let walk_end_of_port = function
  | FC.Out_walk_answered -> Some Laws.Walk_answered
  | FC.Out_walk_blocked -> Some Laws.Walk_blocked
  | FC.Out_walk_failed -> Some Laws.Walk_failed
  | FC.Out_check_passed
  | FC.Out_check_failed
  | FC.Out_check_stopped
  | FC.Out_check_invalid
  | FC.Out_all
  | FC.Out_turn_closed
  | FC.Out_approval_requested
  | FC.Out_approval_approved
  | FC.Out_approval_rejected
  | FC.Out_task_submitted
  | FC.Out_task_created
  | FC.Out_task_claimed
  | FC.Out_task_started
  | FC.Out_task_done
  | FC.Out_task_cancelled
  | FC.Out_verdict_approved
  | FC.Out_verdict_rejected
  | FC.Out_verdict_stopped
  | FC.Out_group_all_idle
  | FC.Out_goal_phase_changed
  | FC.Out_goal_executing
  | FC.Out_goal_verifying
  | FC.Out_goal_awaiting_confirmation
  | FC.Out_goal_completed
  | FC.Out_goal_blocked
  | FC.Out_goal_paused
  | FC.Out_goal_dropped
  | FC.Out_goal_measured | FC.Out_goal_criterion_reviewed
  | FC.Out_panel_settled
  | FC.Out_panel_degraded
  | FC.Out_board_post_published
  | FC.Out_board_comment_published
  | FC.Out_board_upvoted
  | FC.Out_schedule_tick
  | FC.Out_addon_output _
  | FC.Out_addon_exact _
  | FC.Out_addon_action_completed _
  | FC.Out_tool_called
  | FC.Out_tool_succeeded
  | FC.Out_tool_failed
  | FC.Out_utility_fire
  | FC.Out_switch_branch _
  | FC.Out_connector_message
  | FC.Out_owner_mention
  | FC.Out_connector_answer _
  | FC.Out_tool_input _ ->
      None

(* A walk port on another module, or another port on a walk, is refused by
   the jack grammar before the law reads the cable. *)
let law_source ~patch_id (jack : FC.out_jack) : (law_walk, connector_keeper) Laws.cable_source =
  match jack.owner with
  | FC.Mod_walk walk_id -> (
      match walk_end_of_port jack.port with
      | Some walk_end -> Laws.From_walk ((patch_id, walk_id), walk_end)
      | None -> Laws.From_other)
  | FC.Mod_keeper keeper ->
      Patchbay_path_jacks.connector_source
        ~keeper:{ connector_keeper = keeper; patch_id }
        ~review:(fun walk_id -> (patch_id, walk_id)) jack.port
  | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks
  | FC.Mod_verifier | FC.Mod_panel _ | FC.Mod_board _ | FC.Mod_schedule _
  | FC.Mod_addon _ | FC.Mod_tool _ | FC.Mod_utility _ ->
      Laws.From_other

(* The Keeper whose inbox the source walk may answer into: the walk's own
   host. The source walk is a walk of this patch, as every walk address
   resolves only in the patch that declares it. *)
let hosted_by ~walks ~keeper walk_id =
  List.exists
    (fun walk -> FC.equal_slug walk.id walk_id && String.equal walk.keeper keeper)
    walks

let leaves_walk_hosted_by ~walks ~keeper
    (source : (law_walk, connector_keeper) Laws.cable_source) =
  match source with
  | Laws.From_walk ((_, walk_id), (_ : Laws.walk_out)) ->
      hosted_by ~walks ~keeper walk_id
  | Laws.From_connector_message (_ : connector_keeper) -> false
  | Laws.From_connector_answer ((_ : connector_keeper), (_ : law_walk option)) -> false
  | Laws.From_other -> false

let law_target ~patch_id ~walks ~source (jack : FC.in_jack) :
    (law_walk, connector_keeper) Laws.cable_target =
  match jack.target with
  | FC.Mod_walk walk_id -> (
      match jack.port with
      | FC.In_walk_run -> Laws.To_walk_run (patch_id, walk_id)
      | FC.In_keeper_inbox | FC.In_group_dispatch_one | FC.In_group_route_owner
      | FC.In_group_broadcast | FC.In_group_quorum _ | FC.In_panel_deliberate
      | FC.In_addon_refresh | FC.In_addon_act _ | FC.In_utility_trigger
      | FC.In_connector_turn | FC.In_connector_reply | FC.In_tool_run ->
          Laws.To_other)
  | FC.Mod_keeper keeper ->
      Patchbay_path_jacks.connector_target
        ~keeper:{ connector_keeper = keeper; patch_id }
        ~host_inbox:(leaves_walk_hosted_by ~walks ~keeper source) jack.port
  | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks | FC.Mod_verifier
  | FC.Mod_panel _ | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_addon _
  | FC.Mod_tool _ | FC.Mod_utility _ ->
      Laws.To_other

let law_cable ~patch_id ~walks (cable : Patchbay_signal.cable) =
  let source = law_source ~patch_id cable.from_jack in
  {
    Laws.cable_from = source;
    cable_to = law_target ~patch_id ~walks ~source cable.to_jack;
  }

(* What a walk answers to an add-on's exact request. The host reads that answer
   for the add-on, so no cable shows it leaving. The laws are given it as a
   cable to another jack. Only a jack that sends an exact request points to one,
   and what leaves a Gate or a Switch is followed from the cable that entered. *)
let answers_to_add_ons ~walks (patch : Patchbay_loop.patch) :
    (law_walk, connector_keeper) Laws.cable list =
  let asks (cable : Patchbay_signal.cable) =
    List.exists
      (FC.equal_payload_ref_kind FC.Exact_request_ref)
      (FC.produced_ref_kinds cable.from_jack.port)
  in
  let declared walk_id = List.exists (fun walk -> FC.equal_slug walk.id walk_id) walks in
  List.filter_map
    (function
      | FC.Mod_walk walk_id when declared walk_id ->
          Some
            {
              Laws.cable_from =
                Laws.From_walk ((patch.patch_id, walk_id), Laws.Walk_answered);
              cable_to = Laws.To_other;
            }
      | FC.Mod_walk _ | FC.Mod_keeper _ | FC.Mod_group _ | FC.Mod_goal _
      | FC.Mod_tasks | FC.Mod_verifier | FC.Mod_panel _ | FC.Mod_board _
      | FC.Mod_schedule _ | FC.Mod_addon _ | FC.Mod_tool _ | FC.Mod_utility _ ->
          None)
    (Patchbay_loop.arrivals patch ~leaves:asks)

(* Each wiring rule runs on the domain it describes. Pairing belongs to the
   whole patch: an owner may opt into just the answer gate. A second request
   (or reply) is a conflict only for a writer carried by both cables. *)
let per_writer = function
  | Laws.Rule_one_connector_message | Rule_one_connector_answer -> true
  | Rule_unique_walks | Rule_host | Rule_digest_tools | Rule_digest_answer
  | Rule_review_target | Rule_reviewer | Rule_private_answer | Rule_sites | Rule_endpoint
  | Rule_connector_message_target
  | Rule_connector_turn_input | Rule_connector_answer_target | Rule_connector_reply_input
  | Rule_connector_reviewer | Rule_connector_pair -> false

let check ~is_operator_keeper patches =
  let decls =
    List.concat_map
      (fun ((patch : Patchbay_loop.patch), walks) ->
        List.map (law_decl ~is_operator_keeper ~patch_id:patch.patch_id) walks)
      patches
  in
  let rows =
    List.concat_map
      (fun ((patch : Patchbay_loop.patch), walks) ->
        List.map
          (fun (cable : Patchbay_signal.cable) ->
             cable.filter, law_cable ~patch_id:patch.patch_id ~walks cable)
          patch.cables)
      patches
  in
  let check_rules = Laws.check_with equal_law_walk equal_connector_keeper in
  let paths =
    List.filter
      (fun (_, (cable : (_, _) Laws.cable)) ->
         match cable.cable_from with
         | Laws.From_connector_message _ | From_connector_answer _ -> true
         | From_walk _ | From_other -> false)
      rows
  in
  let cables =
    List.map snd rows
    @ List.concat_map (fun (patch, walks) -> answers_to_add_ons ~walks patch) patches
  in
  match paths with
  | [] -> Laws.check equal_law_walk equal_connector_keeper decls cables
  | _ :: _ ->
      let for_writer writer =
        let inputs = List.filter_map (fun (filter, cable) ->
            if Patchbay_signal.selects_writer filter writer then Some cable else None) paths
        in
        check_rules per_writer [] inputs
      in
      let overlaps =
        List.concat_map for_writer Outside_text_vocabulary.channel_writers
        |> List.sort_uniq Stdlib.compare
      in
      check_rules (fun rule -> not (per_writer rule)) decls cables @ overlaps

(* What a refusal is about. *)
type refused = Refused_walk of law_walk | Refused_connector_cable of connector_keeper

let refused : refusal -> refused = function
  | Laws.Duplicate_walk w
  | Laws.Host_not_operator w
  | Laws.Digest_sends_outside w
  | Laws.Digest_answer_elsewhere w
  | Laws.Review_missing w
  | Laws.Reviewer_has_review w
  | Laws.Reviewer_sends_outside w
  | Laws.Reviewer_wired w
  | Laws.Private_answer_elsewhere w
  | Laws.Sites_missing w
  | Laws.Unknown_walk w ->
      Refused_walk w
  | Laws.Connector_message_elsewhere guest
  | Laws.Connector_turn_other_input guest
  | Laws.Connector_answer_elsewhere guest
  | Laws.Connector_reply_other_input guest
  | Laws.Connector_reviewer_elsewhere guest
  | Laws.Connector_message_twice guest
  | Laws.Connector_answer_twice guest
  | Laws.Connector_path_unpaired guest ->
      Refused_connector_cable guest

let refused_patch refusal =
  match refused refusal with
  | Refused_walk (patch_id, (_ : FC.slug)) -> patch_id
  | Refused_connector_cable { connector_keeper = (_ : string); patch_id } -> patch_id

let refusal_to_string (refusal : refusal) =
  let walk =
    match refused refusal with
    | Refused_walk (patch_id, walk_id) ->
        Printf.sprintf "walk:%s of patch '%s'" (FC.slug_to_string walk_id) patch_id
    | Refused_connector_cable { connector_keeper = keeper; patch_id } ->
        Printf.sprintf "keeper:%s in patch '%s'" keeper patch_id
  in
  match refusal with
  | Laws.Duplicate_walk _ -> Printf.sprintf "%s is declared more than once" walk
  | Laws.Host_not_operator _ ->
      Printf.sprintf "%s borrows a Keeper that is not a registered Operator Keeper"
        walk
  | Laws.Digest_sends_outside _ ->
      Printf.sprintf
        "%s reads the memory digest and holds a tool that sends text outside masc"
        walk
  | Laws.Digest_answer_elsewhere _ ->
      Printf.sprintf
        "%s reads the memory digest, and its answer goes somewhere other than its \
         own Keeper's inbox: along a cable from out.answered, or to an add-on \
         whose out.exact it hears"
        walk
  | Laws.Review_missing _ ->
      Printf.sprintf "%s names a reviewer the patch does not declare" walk
  | Laws.Reviewer_has_review _ ->
      Printf.sprintf "%s is named as a reviewer and names a reviewer of its own" walk
  | Laws.Reviewer_sends_outside _ ->
      Printf.sprintf
        "%s is named as a reviewer and holds a tool that sends text outside masc"
        walk
  | Laws.Reviewer_wired _ ->
      Printf.sprintf "%s is named as a reviewer, and a cable plugs into its jacks" walk
  | Laws.Private_answer_elsewhere _ ->
      Printf.sprintf
        "%s holds a tool that reads signed-in pages, and its answer goes somewhere \
         other than its own Keeper's inbox: along a cable from out.answered, or \
         to an add-on whose out.exact it hears"
        walk
  | Laws.Sites_missing _ ->
      Printf.sprintf
        "%s holds a tool that opens web pages and names no sites = [\"...\"] it \
         may open"
        walk
  | Laws.Unknown_walk _ ->
      Printf.sprintf "a cable names %s, which the patch does not declare" walk
  | Laws.Connector_message_elsewhere _ ->
      Printf.sprintf
        "%s: out.connector_message goes only to the same Keeper's in.connector_turn" walk
  | Laws.Connector_turn_other_input _ ->
      Printf.sprintf
        "%s: in.connector_turn takes only the same Keeper's out.connector_message" walk
  | Laws.Connector_answer_elsewhere _ ->
      Printf.sprintf
        "%s: out.connector_answer goes only to the same Keeper's in.connector_reply" walk
  | Laws.Connector_reply_other_input _ ->
      Printf.sprintf
        "%s: in.connector_reply takes only the same Keeper's out.connector_answer, \
         never a walk's answer"
        walk
  | Laws.Connector_reviewer_elsewhere _ ->
      Printf.sprintf
        "%s: the walk that reviews connector answers must use the same Keeper"
        walk
  | Laws.Connector_message_twice _ ->
      Printf.sprintf
        "%s: out.connector_message selects the same writer on multiple enabled cables"
        walk
  | Laws.Connector_answer_twice _ ->
      Printf.sprintf
        "%s: out.connector_answer selects the same writer on multiple enabled cables"
        walk
  | Laws.Connector_path_unpaired _ ->
      Printf.sprintf
        "%s: a connector path needs both cables, out.connector_message to in.connector_turn \
         and out.connector_answer to in.connector_reply"
        walk
