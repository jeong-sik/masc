(** Keeper_prompt — System prompts and Keeper instructions
    for keeper agents. AGENT_CORE-aligned: these functions define agent identity and
    text output. *)

let warned_empty_body = Atomic.make false

let invalid_prompt key detail =
  invalid_arg (Printf.sprintf "missing or invalid prompt %s: %s" key detail)

let render_instruction key vars =
  match Prompt_registry.render_prompt_template key vars with
  | Ok prompt -> prompt
  | Error detail -> invalid_prompt key detail

(* The primary slot shares the fragment rendering contract: an operator's
   file edit can leave it empty or introduce an unresolved variable. *)
let system_prompt_body () : string =
  let key = Prompt_names.keeper in
  let resolved = Prompt_registry.resolve_prompt key in
  match Prompt_registry.render_resolved_prompt_template key resolved [] with
  | Ok body -> body
  | Error detail ->
      if String.trim resolved.effective = ""
         && Atomic.compare_and_set warned_empty_body false true then
        Log.Keeper.warn
          "keeper_prompt: observed an empty shared [keeper] body; empty primary prompts are refused";
      invalid_prompt key detail

(* A System rendered with older articles travels with this
   block, which says how the articles held now differ from its [<norms>]. A
   section is rendered only when it has lines. *)
let constitution_amendments_block (amendments : World_constitution_render.amendments) =
  let section key lines =
    String.trim (render_instruction key [ "articles", lines ])
  in
  let added =
    match amendments.added with
    | [] -> []
    | _ :: _ ->
      [ section Prompt_names.keeper_constitution_amendments_added
          (World_constitution_render.added_lines amendments) ]
  in
  let removed =
    match amendments.removed with
    | [] -> []
    | _ :: _ ->
      [ section Prompt_names.keeper_constitution_amendments_removed
          (World_constitution_render.removed_lines amendments) ]
  in
  String.trim
    (render_instruction Prompt_names.keeper_constitution_amendments
       [ "changes", String.concat "\n" (added @ removed) ])
;;

let constitution_current_block articles =
  String.trim
    (render_instruction Prompt_names.keeper_constitution_current
       [ "articles", World_constitution_render.articles articles ])
;;

(* The sources this turn did not read whole, named after the list. *)
let unread_skill_sources = function
  | [] -> ""
  | _ :: _ as sources ->
    "\n"
    ^ String.trim
        (render_instruction Prompt_names.keeper_available_skills_unread
           [ "sources", String.concat ", " sources ])
;;

let available_skills_block ~rows ~unread_sources =
  String.trim
    (render_instruction Prompt_names.keeper_available_skills
       [ "skills", String.concat "\n" rows; "unread", unread_skill_sources unread_sources ])
;;

let no_available_skills_block ~unread_sources =
  String.trim
    (render_instruction Prompt_names.keeper_available_skills_none
       [ "unread", unread_skill_sources unread_sources ])
;;

let unread_skill_settings_block () =
  String.trim (render_instruction Prompt_names.keeper_available_skills_settings_unread [])
;;

let available_skills_by_search_block ~unread_sources =
  String.trim
    (render_instruction Prompt_names.keeper_available_skills_search
       [ "unread", unread_skill_sources unread_sources ])
;;

let escape_json_tags json =
  String.split_on_char '<' json |> String.concat "\\u003c"
;;

(* An operator can omit a variable in a valid override. Keep the data,
   using the variables of the very template we rendered. Looking for the
   value in the output would mistake part of a title for an ID. *)
let render_reference key fields =
  match Prompt_registry.resolve_and_render_prompt_template key fields with
  | Error detail -> key ^ ": " ^ detail, fields
  | Ok (resolved, text) ->
    let omitted =
      List.filter (fun (variable, _) ->
          not (Prompt_registry.resolution_references_variable resolved ~variable)) fields
    in
    text, omitted
;;

let group_goal_row ~key fields =
  let text, omitted = render_reference key fields in
  let data = List.map (fun (name, value) -> name, `String value) omitted in
  `Assoc (("group_reference", `Bool true) :: ("row", `String text) :: data)
  |> Yojson.Safe.to_string |> escape_json_tags
;;

let group_goal_references = function
  | [] -> None
  | ids ->
    let encoded =
      `List (List.map (fun id -> `String id) ids)
      |> Yojson.Safe.to_string |> escape_json_tags
    in
    let text, omitted = render_reference Prompt_names.keeper_group_goals [ "goal_ids", encoded ] in
    Some (String.concat "\n" (String.trim text :: List.map snd omitted))
;;

let build_keeper_system_prompt
    ~instructions ?(keeper_name = "") ?(workspace_root = "")
    ?(constitution = "") ?(group = Keeper_declared_instructions.Standalone None) () =
  (* The keeper's role is the operator's own text; it goes between the role
     tags as written, with no heading of our own in front of it. *)
  let role =
    let s = String.trim instructions in
    if s = "" then "" else "\n" ^ s ^ "\n"
  in
  (* What this world values ([keeper.worldview]). Every keeper in a world reads
     the same text, so it follows the shared system block. The distribution
     default is an empty [<world>] block; an operator overrides the slot to
     give the world a value system. It always renders: the slot never
     registers empty, so there is no absent case to branch on. *)
  let worldview_block =
    String.trim (render_instruction Prompt_names.keeper_worldview []) ^ "\n\n"
  in
  (* The world's own articles. Every keeper in a world reads the
     same ones, so this sits ahead of the keeper-specific blocks and the shared
     prefix stays maximal. A world that has written none renders nothing, which
     is why adding this moved no bytes for worlds that do not use it. *)
  let constitution_block =
    let s = String.trim constitution in
    if s = "" then ""
    else
      String.trim (render_instruction Prompt_names.keeper_constitution
        [ "articles", s ]) ^ "\n\n"
  in
  let workspace_block =
    if workspace_root = "" then ""
    else
      "\n" ^ String.trim (render_instruction Prompt_names.keeper_workspace
        [ "workspace_root", String_util.escape_xml workspace_root ]) ^ "\n"
  in
  (* Prefix ordering: the shared block comes first for LLM KV cache sharing.
     All keepers share the same <system> text, so keeper-specific blocks come
     after it and the shared prefix stays maximal.

     Identity is stated once, immediately after the shared prefix. *)
  let identity_block =
    if keeper_name = "" then ""
    else
      String.trim (render_instruction Prompt_names.keeper_identity
        [ "keeper_name", String_util.escape_xml keeper_name ]) ^ "\n\n"
  in
  (* The group the keeper belongs to. Its instructions are the operator's text
     for every member, so they go between the group tags as written, behind
     the keeper's own role. Standalone prompts include references here.
     For a turn, World carries the references from the same snapshot. *)
  let group_block =
    let declaration =
      match group with
      | Keeper_declared_instructions.Standalone definition -> definition
      | With_world snapshot -> snapshot.definition
    in
    match declaration with
    | None -> ""
    | Some (definition : Keeper_group_config.t) ->
      let goals =
        match group, definition.goals with
        | _, [] -> []
        | Keeper_declared_instructions.Standalone _, ids ->
          Option.to_list (group_goal_references ids)
        | With_world _, _ :: _ ->
          [ String.trim (render_instruction Prompt_names.keeper_group_goal_scope []) ]
      in
      let checks =
        match definition.checks with
        | [] -> []
        | _ :: _ ->
          let names =
            List.map
              (fun (check : Keeper_group_check.t) ->
                 Patchbay_first_class.slug_to_string check.name)
              definition.checks
          in
          [ String.trim
              (render_instruction Prompt_names.keeper_group_checks
                 [ "check_names", String_util.escape_xml (String.concat ", " names) ])
          ]
      in
      (match
         List.filter (fun part -> not (String.equal part ""))
           (String.trim definition.instructions :: (goals @ checks))
       with
       | [] -> ""
       | parts ->
         String.concat
           ""
           [ "\n"
           ; String.trim
               (render_instruction Prompt_names.keeper_tags_group_open
                  [ "group_name", String_util.escape_xml definition.name ])
           ; "\n"
           ; String.concat "\n" parts
           ; "\n"
           ; String.trim (render_instruction Prompt_names.keeper_tags_group_close [])
           ])
  in
  (* The wrapping tags are slots in keeper.md ([keeper.tags.*]); the newlines
     between blocks are structure and stay here. *)
  String.concat
    ""
    [ (* ── Shared prefix (identical across all keepers) ────────── *)
      render_instruction Prompt_names.keeper_tags_system_open []
    ; "\n"
    ; system_prompt_body ()
    ; "\n"
    ; render_instruction Prompt_names.keeper_tags_system_close []
    ; "\n\n"
    ; (* ── World-shared blocks ────────────────────────────────── *)
      worldview_block
    ; constitution_block
    ; (* ── Keeper-specific blocks ─────────────────────────────── *)
      identity_block
    ; workspace_block
    ; (* The keeper's role. The Goals a keeper can pick up ride the turn's
         own context, where they change without rewriting the prefix every
         keeper shares. *)
      render_instruction Prompt_names.keeper_tags_instructions_open []
    ; role
    ; render_instruction Prompt_names.keeper_tags_instructions_close []
    ; group_block
    ]
;;
