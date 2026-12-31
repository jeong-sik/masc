let config_error ~field detail =
  Agent_core.Error.Config (Agent_core.Error.InvalidConfig { field; detail })
;;

(* Split a goal into the text the CLI receives and the images that ride with it.
   [text_of_blocks] rejects every non-text block; this admits [Image] for the
   transports that carry one, and keeps rejecting the rest so a block nobody
   projects cannot slip through as silence. Only [Stored] images are carried,
   read back from the store here, at the CLI boundary: a [Url] or [File_id]
   source names bytes this process never read, and the CLI has no way to fetch
   them. *)
let text_and_images_of_blocks ~media_store ~runtime_label ~field blocks =
  let rec loop texts images = function
    | [] -> Ok (String.concat "\n" (List.rev texts), List.rev images)
    | Agent_core.Types.Text text :: rest -> loop (text :: texts) images rest
    | Agent_core.Types.Image { media_type; source } :: rest ->
      (match source with
       | Agent_core.Types.Stored stored ->
         (match media_store.Agent_core.History.get stored with
          | Ok raw ->
            loop
              texts
              ({ Runtime_official_client_tool.media_type
               ; base64_data = Base64.encode_string raw
               }
               :: images)
              rest
          | Error error -> Error (Agent_core.Error.Media error))
       | Agent_core.Types.Url _ | Agent_core.Types.File_id _ ->
         Error
           (config_error
              ~field
              (runtime_label ^ " image projection admits stored sources only")))
    | Agent_core.Types.(
        Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _
        | ToolReference _ | ToolResult _ | Document _ | Audio _)
      :: _ ->
      Error
        (config_error
           ~field
           (runtime_label ^ " projection admits text and image blocks only"))
  in
  loop [] [] blocks
;;

let text_of_blocks ~runtime_label ~field blocks =
  let rec loop texts = function
    | [] -> Ok (String.concat "\n" (List.rev texts))
    | Agent_core.Types.Text text :: rest -> loop (text :: texts) rest
    | Agent_core.Types.(
        Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _
        | ToolReference _ | ToolResult _ | Document _ | Image _ | Audio _)
      :: _ ->
      Error
        (config_error
           ~field
           (runtime_label ^ " official-client projection admits text blocks only"))
  in
  loop [] blocks
;;

let encode_history_message =
  Keeper_official_client_context_codec.(encode Canonical_source)
;;

let encode_start_message ~started_at =
  Keeper_official_client_context_codec.(encode (Session_start { started_at }))
;;

let user_message text : Agent_core.Types.message =
  { origin = Llm_provider.Types.Conversation;  role = User
  ; content = [ Text text ]
  ; name = None
  ; tool_call_id = None
  ; metadata = []
  }
;;

(* Official-client adapters own their provider instruction projection. Keep
   dynamic context on that System path rather than copying Agent Core's
   synthetic User-message encoding, while retaining the shared typed identity
   used by prompt attribution and input-window projection.

   The Librarian's working state rides the same System path, so it reaches
   the client the way each adapter delivers System text: Claude Code joins it
   into [--system-prompt] on every turn, a resume included
   ([Keeper_claude_code_runtime]); an ACP start renders it as a [SYSTEM:]
   section ahead of the history ([Keeper_acp_runtime]). The Agent
   Core lane sends the same text as a [User] message, which only that lane's
   wire has. The text names itself a summary to use as context, not as new
   instructions ([Keeper_turn_continuity.working_state_text]).

   The two carry different tags. The composition check over a request expects
   exactly one per-turn carrier; a working state stamped with the carrier's
   tag made every request that carried both fail it as a repeated carrier.
   The working state carries {!Runtime_model_input_tail_window.working_state_metadata},
   as on the Agent Core lane, and the adapters select both through
   [is_composed_system_context]. *)
let system_context_message ~origin ~metadata text : Agent_core.Types.message =
  { origin; role = System
  ; content = [ Text text ]
  ; name = None
  ; tool_call_id = None
  ; metadata
  }
;;

let extra_system_context_message text =
  system_context_message
    ~origin:Agent_core.Types.System_context ~metadata:[]
    text
;;

let working_state_message text =
  system_context_message
    ~origin:Agent_core.Types.Agent_instruction ~metadata:Runtime_model_input_tail_window.working_state_metadata
    text
;;

let is_composed_system_context (message : Agent_core.Types.message) =
  (message.origin = Agent_core.Types.System_context)
  || Runtime_model_input_tail_window.is_working_state message
  || Keeper_client_tool_outbox.is_context_message message
;;

let history_role_label = function
  | Agent_core.Types.System -> "SYSTEM:\n"
  | Agent_core.Types.User -> "USER:\n"
  | Agent_core.Types.Assistant -> "ASSISTANT:\n"
  | Agent_core.Types.Tool -> "TOOL:\n"
;;

(* The issuer carries a Completion Authority event and
   the Goals awaiting proof as blocks of its context carrier, which the Agent
   Core lane sends at the request's tail. An official client puts the
   System-role carrier where the vendor keeps it for the session (Claude
   Code's recorded [--system-prompt], Codex [developerInstructions]), and what
   is kept there outlives its turn: an event, or a Goal's phase after the Goal
   left it. The official turn therefore takes these blocks out of the carrier
   once and delivers them as current-turn input: in front of the Start prompt
   and on every Resume. *)
type turn_block =
  { block : Prompt_block_id.t
  ; text : string
  }

(* The blocks one official turn took out of its carrier, in carrier order. *)
type turn_observation = { first : turn_block; others : turn_block list }

let turn_blocks observation = observation.first :: observation.others

let is_turn_block = function
  | Prompt_block_id.(Completion_authority | Goals_awaiting_proof) -> true
  | Prompt_block_id.(
      Keeper_instructions | Dynamic_context | Active_goals | Direct_input_source | Constitution_amendments
      | Available_skills | Temporal_summary | Memory_os_recall | Librarian_working_context | Recalled_memory
      | Recalled_memory_status | Operator_note | Arrived_stimuli | Meter) -> false
;;

let turn_block_message turn_block = extra_system_context_message turn_block.text

(* A blank line between rendered messages and before the goal. *)
let resume_section_separator = "\n\n"

(* A rendered message as it goes out: its role label, then the message
   through the canonical codec. *)
let rendered_text (message : Agent_core.Types.message) =
  history_role_label message.role ^ encode_history_message message
;;

let carrier_text (message : Agent_core.Types.message) =
  match message.origin, message.content with
  | Agent_core.Types.System_context, [ Agent_core.Types.Text text ] -> Some text
  | Agent_core.Types.System_context,
    ( []
    | [ Agent_core.Types.(
          Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _
          | ToolReference _ | ToolResult _ | Document _ | Image _ | Audio _) ]
    | _ :: _ :: _ )
  | Agent_core.Types.(
      Conversation | Historical_system_context | Recovery_instruction
      | Tool_result_followup | Agent_instruction | Outside_context), _ -> None
;;

(* Take every turn block out of [issuer]'s carrier, one after another in
   carrier order: [rest] is the issuer re-issued without them. [None] when a turn block
   cannot be taken out exactly once ({!Keeper_context_assembly.split_block}),
   which keeps the carrier whole. *)
let split_turn_blocks (issuer : Keeper_context_assembly.t) =
  List.fold_left
    (fun split (id, _) ->
       match split with
       | None -> None
       | Some (current, taken) when is_turn_block id ->
         Option.map
           (fun (rest, text) -> rest, { block = id; text } :: taken)
           (Keeper_context_assembly.split_block id current)
       | Some _ -> split)
    (Some (issuer, []))
    issuer.blocks
  |> Option.map (fun (rest, taken) -> rest, List.rev taken)
;;

(* The receipt of the carrier an official turn hands its client when the
   issuer's carrier is in the messages: what is left after the turn blocks
   leave it, which is [None] when they were the carrier's only blocks. *)
let transmitted_carrier_receipt (issuer : Keeper_context_assembly.t) =
  match split_turn_blocks issuer with
  | Some (rest, _) -> rest.receipt
  | None -> issuer.receipt
;;

(* Split only the carrier the issuer composed, found exactly once. A stale or
   missing issuer keeps the messages and the composition as they are. *)
let split_turn_observation ~composed_context messages =
  let unsplit = messages, composed_context, None in
  match composed_context with
  | None -> unsplit
  | Some (issuer : Keeper_context_assembly.t) ->
    (match issuer.extra_system_context, split_turn_blocks issuer with
     | Some carrier, Some (rest, first :: others) ->
       let is_issued message = Option.equal String.equal (carrier_text message) (Some carrier) in
       (match List.filter is_issued messages with
        | [ _ ] ->
          let replace (message : Agent_core.Types.message) =
            if not (is_issued message) then [ message ]
            else
              Option.to_list
                (Option.map (fun text -> { message with content = [ Agent_core.Types.Text text ] })
                   rest.extra_system_context)
          in
          ( List.concat_map replace messages
          , Some rest
          , Some { first; others } )
        | [] | _ :: _ :: _ -> unsplit)
     | None, _ | Some _, (None | Some (_, [])) -> unsplit)
;;

(* A vendor may keep its first System for the whole session, so Start sends
   the issued System as it is: its only observation is the Goal, which keeps
   its Start/held policy. The turn blocks leave the carrier whenever the
   issuer's carrier is found exactly once; the System plays no part in that,
   because they are not in the System. The composition names the
   issuer only when its issued System is exactly the System sent; never borrow
   a receipt from another composition. *)
let project_start_system ~system_prompt ~composed_context messages =
  let messages, composed_context, turn_observation =
    split_turn_observation ~composed_context messages in
  let composed_context =
    match Option.bind composed_context (fun assembly ->
        assembly.Keeper_context_assembly.system_prompt) with
    | Some issued when String.equal issued.text system_prompt -> composed_context
    | Some _ -> None
    | None -> composed_context
  in
  let start_context =
    match turn_observation with
    | None -> ""
    | Some observation ->
      String.concat resume_section_separator
        (List.map
           (fun turn_block -> rendered_text (turn_block_message turn_block))
           (turn_blocks observation))
  in
  messages, start_context, composed_context, turn_observation
;;

let is_carried_on_resume message =
  is_composed_system_context message || Keeper_official_task_reference.is_reference message
;;

let standing_system_blocks =
  Prompt_block_id.[ Constitution_amendments; Active_goals; Direct_input_source ]
;;

let supported_standing_system_observation = function
  | Keeper_context_assembly.Current_norms _
  | Keeper_context_assembly.Active_goals _
  | Keeper_context_assembly.Direct_input_source _ -> true
  (* A standing kind goes out again on every resume that carries the
     replacement notice. The Skill list goes out when it changes, as a block. *)
  | Keeper_context_assembly.Skill_catalog _
  | Keeper_context_assembly.Goals_awaiting_proof _ -> false
;;

let standing_system_replacement_notice =
  let kinds =
    String.concat ", " (List.map Prompt_block_id.to_string standing_system_blocks)
  in
  "Current host-issued System observation snapshot for: " ^ kinds ^ ".\n"
  ^ "This snapshot replaces earlier System observations of those kinds. "
  ^ "An omitted kind has no current System observation. "
  ^ "Other current-turn observations remain independent."
;;

type canonical_system_guard =
  { guard_system_prompt : string
  ; guard_rest : (string * Yojson.Safe.t) list
  ; resume_system_notice : string option
  }

let canonical_system_guard ~raw_system_prompt ~static_notes ~composed_context =
  let join_notes base = String.concat "\n\n" (base :: static_notes) in
  let partition =
    Option.bind composed_context (fun (assembly : Keeper_context_assembly.t) ->
      match assembly.system_prompt with
      | Some issued
        when String.equal issued.text raw_system_prompt
             && List.for_all supported_standing_system_observation issued.observations ->
        Some issued
      | Some _ | None -> None)
  in
  match partition with
  | Some issued ->
    { guard_system_prompt = join_notes issued.base_text
    ; guard_rest = [ "system_prompt_scope", `String "issued_base_with_resume_snapshot" ]
    ; resume_system_notice = Some standing_system_replacement_notice
    }
  | None ->
    { guard_system_prompt = join_notes raw_system_prompt
    ; guard_rest = []
    ; resume_system_notice = None
    }
;;

module Session_store = Keeper_official_client_session_store

type composed_context = Keeper_context_assembly.t

type resume_delivery =
  { prompt : string
  ; block_actions : (Prompt_block_id.t * Runtime_prompt_delivery.action) list
  ; held_context : Session_store.held_context list
  ; unchanged_sections : Keeper_context_layers.source list
  ; partly_held_sections : Keeper_context_layers.source list
  }

(* One row of a World State section with rows, and the name and digest a
   session holds it under. *)
type world_state_row =
  { row_text : string
  ; row_held : Session_store.held_context
  }

(* How a resume compares one section: as one text, or as its head and tail and
   each row between them ({!Keeper_context_layers.Head_and_rows}). *)
type world_state_division =
  | One_text
  | Rows of { head : string; rows : world_state_row list; tail : string }

(* One World State section of a [Dynamic_context] block whose renderer
   partition the assembly kept: what rendered it, its exact text, the name and
   digest a session holds it under -- for a section with rows, its head and
   tail -- and how a resume compares it. *)
type world_state_section =
  { section : Keeper_context_layers.source
  ; section_text : string
  ; section_held : Session_store.held_context
  ; division : world_state_division
  }

(* What a resume compares with what the session holds: the carried context as
   one text, the World State sections of its [Dynamic_context] block, or the
   facts of its [Memory_os_recall] block. *)
type carried_body =
  | Whole_text
  | World_state_sections of world_state_section list
  | Memory_rows of Keeper_context_assembly.memory_block

type carried_source =
  | Message_context
  | Issued_system_observation of Prompt_block_id.t
  | Turn_observation of turn_block

(* One carried context a turn composes: its name and digest, whether a resume
   sends it again when the session holds the same bytes, the message a
   resume renders for it, and what a resume compares. *)
type carried =
  { held : Session_store.held_context
  ; resent_when_held : bool
  ; message : Agent_core.Types.message
  ; body : carried_body
  ; source : carried_source
  }

let carried_message context message =
  { held = { Session_store.context; sha256 = Agent_core_sha256.hex (encode_history_message message) }
  ; resent_when_held = false
  ; message
  ; body = Whole_text
  ; source = Message_context
  }
;;

let held_section section sha256 =
  { Session_store.context = Session_store.Context_section section; sha256 }
;;

let world_state_row section row_text =
  let sha256 = Agent_core_sha256.hex row_text in
  { row_text
  ; row_held =
      { Session_store.context = Session_store.Context_section_row { section; row_sha256 = sha256 }
      ; sha256
      }
  }
;;

(* Rows that repeat one text cannot be named apart, so such a section is
   compared as one text. *)
let world_state_section
      { Keeper_context_layers.section_source = section; section_text; section_rows }
  =
  let one_text =
    { section; section_text; section_held = held_section section (Agent_core_sha256.hex section_text)
    ; division = One_text }
  in
  match section_rows with
  | Keeper_context_layers.Whole_section -> one_text
  | Keeper_context_layers.Head_and_rows { head; rows; tail } ->
    let rows = List.map (world_state_row section) rows in
    let digests = List.map (fun row -> row.row_held.Session_store.sha256) rows in
    if List.compare_lengths (List.sort_uniq String.compare digests) digests <> 0
    then one_text
    else
      { section; section_text; section_held = held_section section (Agent_core_sha256.hex (head ^ tail))
      ; division = Rows { head; rows; tail } }
;;

let held_memory_row (memory_id, row_text) =
  { Session_store.context = Session_store.Context_memory_row { memory_id }
  ; sha256 = Agent_core_sha256.hex row_text
  }
;;

let held_rows_of section =
  match section.division with
  | One_text -> []
  | Rows { rows; _ } -> List.map (fun row -> row.row_held) rows
;;

(* A block is compared section by section only when it is the
   [Dynamic_context] block and the assembly kept the renderer's partition of
   its exact text with every section named apart. Fleet messages and recent
   actions change on nearly every turn, so compared as one block the World
   State went out whole on every resume, and the unchanged wiki contents,
   memory ledger and own Board posts piled up in the session with it.
   The [Memory_os_recall] block is compared fact by fact when the assembly
   kept its division. Its head names the snapshot's revision, so as one text
   it went out whole after every Librarian commit, whatever that changed. *)
let block_body assembly = function
  | Prompt_block_id.Dynamic_context ->
    (match Keeper_context_assembly.dynamic_context_sections assembly with
     | Some sections -> World_state_sections (List.map world_state_section sections)
     | None -> Whole_text)
  | Prompt_block_id.Memory_os_recall ->
    (match assembly.Keeper_context_assembly.memory_block with
     | Some block -> Memory_rows block
     | None -> Whole_text)
  | Prompt_block_id.(
      Keeper_instructions | Active_goals | Direct_input_source | Completion_authority | Goals_awaiting_proof
      | Constitution_amendments | Available_skills | Temporal_summary | Librarian_working_context | Recalled_memory
      | Recalled_memory_status | Operator_note | Arrived_stimuli | Meter) -> Whole_text
;;

(* The context carrier splits into its typed blocks only when it is the exact
   renderer-issued assembly [composed_context] names, without an existing
   prefix. Otherwise the whole carrier is one carried context.
   A block's digest is the one its turn record keeps, the sha256 of its raw
   text. *)
let carried_of_message ~composed_context (message : Agent_core.Types.message) =
  if Keeper_official_task_reference.is_reference message
  then [ carried_message Session_store.Historical_task_reference message ]
  else if Keeper_client_tool_outbox.is_context_message message
  then [ carried_message Session_store.Tool_result_receipts message ]
  else if Runtime_model_input_tail_window.is_working_state message
  then [ carried_message Session_store.Librarian_working_state message ]
  else if is_composed_system_context message
  then (
    let blocks =
      match composed_context, message.content with
      | Some assembly, [ Agent_core.Types.Text text ] ->
        Keeper_context_assembly.blocks_for_carrier assembly text
        |> Option.map (fun blocks -> assembly, blocks)
      | Some _,
        ( []
        | [ Agent_core.Types.(
              Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _
              | ToolReference _ | ToolResult _ | Document _ | Image _ | Audio _) ]
        | _ :: _ :: _ )
      | None, _ -> None
    in
    match blocks with
    | Some (assembly, blocks) ->
      List.map
        (fun (block, text) ->
           { held =
               { Session_store.context = Session_store.Context_block block
               ; sha256 = Agent_core_sha256.hex text
               }
           ; resent_when_held = Prompt_block_id.resent_when_held block
           ; message = extra_system_context_message text
           ; body = block_body assembly block
           ; source = Message_context
           })
        blocks
    | None -> [ carried_message Session_store.Context_carrier message ])
  else []
;;

let carried_context ~turn_observation ~composed_context messages =
  let observations = match Option.bind composed_context (fun assembly ->
      assembly.Keeper_context_assembly.system_prompt) with
    | None -> []
    | Some issued -> List.map (fun observation ->
        let block, text = Keeper_context_assembly.observation_block observation in
        { held = { Session_store.context = Session_store.Context_block block
                 ; sha256 = Agent_core_sha256.hex text }
        ; resent_when_held = Prompt_block_id.resent_when_held block
        ; message = user_message text
        ; body = Whole_text
        ; source = Issued_system_observation block }) issued.observations in
  let turn = match turn_observation with
    | None -> []
    | Some observation ->
      List.map (fun turn_block ->
          { held = { Session_store.context = Session_store.Context_block turn_block.block
                   ; sha256 = Agent_core_sha256.hex turn_block.text }
          ; resent_when_held = Prompt_block_id.resent_when_held turn_block.block
          ; message = turn_block_message turn_block
          ; body = Whole_text
          ; source = Turn_observation turn_block })
        (turn_blocks observation) in
  observations @ turn @ List.concat_map (carried_of_message ~composed_context) messages
;;

(* What the session holds once it has this carried context: the context under
   its name, or each World State section a resume may leave out. What is sent
   on every resume is never left out, so it is not recorded. *)
let held_of_item item =
  match item.body with
  | Whole_text -> if item.resent_when_held then [] else [ item.held ]
  | Memory_rows block ->
    item.held :: List.map held_memory_row block.Keeper_context_assembly.memory_rows
  | World_state_sections sections ->
    List.concat_map
      (fun section ->
         match Keeper_context_layers.resend_on_resume section.section with
         | Keeper_context_layers.Sent_every_resume -> []
         | Keeper_context_layers.(Sent_when_changed | Sent_with_other_sections) ->
           section.section_held :: held_rows_of section)
      sections
;;

let held_of_carried carried = List.concat_map held_of_item carried

(* Encoding and hashing the carried context is CPU work over immutable
   messages, for this and [resume_prompt]. *)
let start_held_context ~turn_observation ?composed_context messages =
  Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
    held_of_carried (carried_context ~turn_observation ~composed_context messages))
;;

(* Blocks sent together read as one carrier, as they do on a start. *)
let is_block item =
  match item.source with
  | Issued_system_observation _ | Turn_observation _ -> false
  | Message_context ->
    (match item.held.Session_store.context with
     | Session_store.Context_block _ -> true
     | Session_store.Context_section _
     | Session_store.Context_section_row _
     | Session_store.Context_memory_row _
     | Session_store.Context_carrier
     | Session_store.Librarian_working_state
     | Session_store.Historical_task_reference | Session_store.Tool_result_receipts
     | Session_store.Codex_system_prompt -> false)
;;

let block_text item =
  match item.message.Agent_core.Types.content with
  | [ Agent_core.Types.Text text ] -> Some text
  | []
  | [ Agent_core.Types.(
        Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolUse _
        | ToolReference _ | ToolResult _ | Document _ | Image _ | Audio _) ]
  | _ :: _ :: _ -> None
;;

let block_id item = match item.held.Session_store.context with
  | Session_store.Context_block id -> Some id
  | Session_store.Context_section _ | Session_store.Context_section_row _
  | Session_store.Context_memory_row _
  | Session_store.Context_carrier
  | Session_store.Librarian_working_state
  | Session_store.Historical_task_reference | Session_store.Tool_result_receipts
  | Session_store.Codex_system_prompt -> None

let sections_notice key sections =
  Prompt_registry.render_prompt_template
    key
    [ "sections", String.concat ", " (List.map Keeper_context_layers.source_name sections) ]
;;

let unchanged_sections_notice =
  sections_notice Prompt_names.keeper_world_frame_unchanged_sections
;;

let held_rows_notice = sections_notice Prompt_names.keeper_world_frame_held_rows_sections

(* Wording without the ids is no line: the facts it stands for would be neither
   sent nor named. *)
let still_current_line ~held ~listed memory_ids =
  let previous =
    List.filter_map (fun (entry : Session_store.held_context) ->
      match entry.context with
      | Session_store.Context_memory_row { memory_id } -> Some memory_id
      | Session_store.(
          Context_section_row _ | Context_block _ | Context_section _ | Context_carrier
          | Librarian_working_state | Historical_task_reference | Tool_result_receipts
          | Codex_system_prompt) -> None) held
  in
  let prefix, values =
    Keeper_memory_os_types.held_memory_id_prefixes ~known:(previous @ listed) memory_ids
  in
  let key = Prompt_names.keeper_context_memory_os_recall_still_current in
  let required_variables = [ "memory_ids" ] in
  match Prompt_registry.resolve_and_render_prompt_template ~required_variables key
          [ "memory_id_prefix", prefix; "memory_ids", String.concat " " values ] with
  | Error _ as error -> error
  | Ok (resolution, line) ->
    if Prompt_registry.resolution_references_variable resolution ~variable:"memory_id_prefix"
    then Ok line
    else
      (* An older override expects each name to carry its own scheme.
         Reuse the same resolved template even if a file changed meanwhile. *)
      let names = List.map (fun value -> prefix ^ value) values in
      Prompt_registry.render_resolved_prompt_template ~required_variables key resolution
        [ "memory_ids", String.concat ", " names ]
;;

(* One World State section a resume sends: whole, or for a section with rows
   the session holds in part, its head, the rows the session lacks and its
   tail. [held_rows] is never empty. *)
type section_out =
  | Section_whole of world_state_section
  | Section_new_rows of
      { section : world_state_section
      ; head : string
      ; tail : string
      ; sent_rows : world_state_row list
      ; held_rows : world_state_row list
      }

(* What a resume sends for one carried context: all of it, or the World State
   sections the session does not hold unchanged with the lines naming the ones
   it holds unchanged and the ones it holds in part, or the memory block's
   text with the facts the session holds named by id in place of their rows.
   [notices] is never empty. *)
type sent =
  | Sent_whole of carried
  | Sent_new_facts of { item : carried; text : string }
  | Sent_changed_sections of
      { item : carried
      ; sections : section_out list
      ; unchanged : world_state_section list
      ; notices : string list
      }

type carried_delivery =
  | Already_held
  | Sent of sent

(* How much of one World State section the session holds. A section sent on
   every resume is never held. Of a section with rows, the session holds part
   when the rows it holds run on into this window ({!held_run}) and it lacks a
   later row or the head; otherwise it is sent the section whole. *)
type section_holding =
  | Holds_none
  | Holds_all
  | Holds_rows of
      { head : string
      ; tail : string
      ; sent_rows : world_state_row list
      ; held_rows : world_state_row list
      }

(* The digests of the rows of [section] the session holds, in the order it was
   sent them: [held_of_item] names rows in render order and the store keeps the
   list as written. *)
let held_row_digests ~held section =
  List.filter_map
    (fun (entry : Session_store.held_context) ->
       match entry.context with
       | Session_store.Context_section_row { section = held_in; row_sha256 }
         when held_in = section -> Some row_sha256
       | Session_store.(
           Context_section_row _ | Context_memory_row _ | Context_block _ | Context_section _
           | Context_carrier
           | Librarian_working_state | Historical_task_reference
           | Tool_result_receipts | Codex_system_prompt) -> None)
    held
;;

(* How many rows at the start of [rows] continue the rows the session holds:
   the length of the longest run that ends what it holds and starts [rows].
   That is how the window moves, one turn at a time at its end. A row the
   renderer wrote again in place -- its task relation changes when the keeper
   selects another task -- breaks the run, and the session's copy of that
   turn would contradict the new one, so the run is then 0 and the section
   goes out whole. *)
let held_run ~held_digests rows =
  let digests = List.map (fun row -> row.row_held.Session_store.sha256) rows in
  let rec longest = function
    | [] -> 0
    | _ :: shorter as suffix ->
      if List_util.is_prefix ~equal:String.equal suffix digests
      then List.length suffix
      else longest shorter
  in
  longest held_digests
;;

let section_holding ~held section =
  let holds entry = List.mem entry held in
  let holds_every_row =
    match section.division with
    | One_text -> true
    | Rows { rows; _ } -> List.for_all (fun row -> holds row.row_held) rows
  in
  match Keeper_context_layers.resend_on_resume section.section with
  | Keeper_context_layers.Sent_every_resume -> Holds_none
  | Keeper_context_layers.Sent_with_other_sections ->
    if holds section.section_held && holds_every_row then Holds_all else Holds_none
  | Keeper_context_layers.Sent_when_changed ->
    (match section.division with
     | One_text -> if holds section.section_held then Holds_all else Holds_none
     | Rows { head; rows; tail } ->
       (match held_run ~held_digests:(held_row_digests ~held section.section) rows with
        | 0 -> Holds_none
        | run ->
          let held_rows = List.filteri (fun index _ -> index < run) rows in
          let sent_rows = List.filteri (fun index _ -> index >= run) rows in
          (match sent_rows with
           | [] when holds section.section_held -> Holds_all
           | [] | _ :: _ -> Holds_rows { head; tail; sent_rows; held_rows })))
;;

(* What the memory block sends a session that holds some of its facts: the rows
   the session does not hold as they now read, and one line naming by id the
   listed facts it does. The line names what still holds, never what stopped
   holding: a lane may forget what a session holds while the session keeps it,
   and a fact that is only not listed is still stored. A session that holds
   none of the listed facts gets the block whole. *)
let memory_delivery ~held item (block : Keeper_context_assembly.memory_block) =
  let kept, missing =
    List.partition (fun row -> List.mem (held_memory_row row) held) block.memory_rows
  in
  match kept with
  | [] -> Sent_whole item
  | _ :: _ ->
    let listed = List.map fst block.memory_rows in
    (match still_current_line ~held ~listed (List.map fst kept) with
     | Error detail ->
       Log.Keeper.warn "memory resume line did not render; sending every fact: %s" detail;
       Sent_whole item
     | Ok line ->
       Sent_new_facts
         { item
         ; text =
             block.memory_head
             ^ String.concat "" (List.map snd missing)
             ^ "\n" ^ line ^ block.memory_tail
         })
;;

let carried_delivery ~held item =
  let holds entry = List.mem entry held in
  match item.body with
  | Whole_text ->
    if (not item.resent_when_held) && holds item.held then Already_held
    else Sent (Sent_whole item)
  | Memory_rows block ->
    if holds item.held then Already_held else Sent (memory_delivery ~held item block)
  | World_state_sections sections ->
    let holdings = List.map (fun section -> section, section_holding ~held section) sections in
    let holds_all = function
      | Holds_all -> true
      | Holds_none | Holds_rows _ -> false
    in
    if List.for_all (fun (_, holding) -> holds_all holding) holdings
    then Already_held
    else (
      (* The frame and the sections sent on every resume go out whenever any
         section does; only a section sent when changed is ever left out. *)
      let out, unchanged =
        let out_rev, unchanged_rev =
          List.fold_left
            (fun (out, unchanged) (section, holding) ->
               match holding with
               | Holds_rows { head; tail; sent_rows; held_rows } ->
                 Section_new_rows { section; head; tail; sent_rows; held_rows } :: out, unchanged
               | Holds_all ->
                 (match Keeper_context_layers.resend_on_resume section.section with
                  | Keeper_context_layers.Sent_when_changed -> out, section :: unchanged
                  | Keeper_context_layers.(Sent_every_resume | Sent_with_other_sections) ->
                    Section_whole section :: out, unchanged)
               | Holds_none -> Section_whole section :: out, unchanged)
            ([], [])
            holdings
        in
        List.rev out_rev, List.rev unchanged_rev
      in
      let partly =
        List.filter_map
          (function
            | Section_new_rows { section; _ } -> Some section.section
            | Section_whole _ -> None)
          out
      in
      let notices =
        List.filter_map
          (fun (render, sources) ->
             match sources with
             | [] -> None
             | _ :: _ -> Some (render sources))
          [ unchanged_sections_notice, List.map (fun section -> section.section) unchanged
          ; held_rows_notice, partly
          ]
      in
      match notices with
      | [] -> Sent (Sent_whole item)
      | _ :: _ ->
        (match List.find_map (function Error detail -> Some detail | Ok _ -> None) notices with
         | Some detail ->
           (* Leaving a section or a row out is sound only beside the line that
              names it, so without that line every section goes out whole. *)
           Log.Keeper.warn
             "World State resume line did not render; sending every section: %s"
             detail;
           Sent (Sent_whole item)
         | None ->
           Sent
             (Sent_changed_sections
                { item; sections = out; unchanged
                ; notices = List.filter_map Result.to_option notices })))
;;

let sent_item = function
  | Sent_whole item | Sent_changed_sections { item; _ } | Sent_new_facts { item; _ } -> item
;;

let section_out_text = function
  | Section_whole section -> section.section_text
  | Section_new_rows { head; tail; sent_rows; _ } ->
    head ^ String.concat "" (List.map (fun row -> row.row_text) sent_rows) ^ tail
;;

let sent_text = function
  | Sent_whole item -> block_text item
  | Sent_changed_sections { sections; _ } ->
    Some (String.concat "" (List.map section_out_text sections))
  | Sent_new_facts { text; _ } -> Some text
;;

let sent_unchanged = function
  | Sent_whole _ | Sent_new_facts _ -> []
  | Sent_changed_sections { unchanged; _ } ->
    List.map (fun section -> section.section) unchanged
;;

(* The rows each section sent in part left out, by digest. *)
let sent_held_rows = function
  | Sent_whole _ | Sent_new_facts _ -> []
  | Sent_changed_sections { sections; _ } ->
    List.filter_map
      (function
        | Section_whole _ -> None
        | Section_new_rows { section; held_rows; _ } ->
          Some
            ( section.section
            , List.map (fun row -> row.row_held.Session_store.sha256) held_rows ))
      sections
;;

let sent_notices = function
  | Sent_whole _ | Sent_new_facts _ -> []
  | Sent_changed_sections { notices; _ } -> notices
;;

(* The line goes out as its own System message after the carrier it speaks
   for. *)
let unchanged_sections_message notice =
  extra_system_context_message notice
;;

let rec rendered_messages = function
  | [] -> []
  | sent :: rest when is_block (sent_item sent) ->
    let rec take_blocks texts notices = function
      | next :: rest when is_block (sent_item next) ->
        (match sent_text next, block_id (sent_item next) with
         | Some text, Some _ ->
           take_blocks (text :: texts) (List.rev_append (sent_notices next) notices) rest
         | _ -> (texts, notices), next :: rest)
      | rest -> (texts, notices), rest in
    (match sent_text sent, block_id (sent_item sent) with
     | Some text, Some _ ->
       let (texts, notices), rest =
         take_blocks [text] (List.rev (sent_notices sent)) rest in
       extra_system_context_message (String.concat resume_section_separator (List.rev texts))
       :: List.rev_map unchanged_sections_message notices
       @ rendered_messages rest
     | _ -> (sent_item sent).message :: rendered_messages rest)
  | sent :: rest -> (sent_item sent).message :: rendered_messages rest
;;

(* Project the very same choices that render the outgoing message. Neither
   an identical digest nor a smaller prompt proves which pieces went out.
   The caller already excludes observations sent via the Developer packet.
   Others go through this User prompt even when issued as System observations.
   Private connector sections are removed from the captured World State,
   so omit that block's action. *)
let resume_block_action ~private_world (item, delivery) =
  match block_id item with
  | None -> None
  | Some id when private_world && Prompt_block_id.equal id Dynamic_context -> None
  | Some id ->
    let action : Runtime_prompt_delivery.action =
      match delivery with
      | Already_held -> Held
      | Sent (Sent_whole _) -> Whole
      | Sent (Sent_new_facts _ | Sent_changed_sections _) -> Partial
    in
    Some (id, action)
;;

let compose_resume_prompt ~goal ~held ~turn_observation ~composed_context
    ~system_observations_in_developer messages =
  let carried = carried_context ~turn_observation ~composed_context messages
    |> List.filter (fun item -> match item.source with
      | Issued_system_observation block ->
        not (List.exists (fun observation ->
          let current_block, text = Keeper_context_assembly.observation_block observation in
          Prompt_block_id.equal block current_block && item.held.sha256 = Agent_core_sha256.hex text)
          system_observations_in_developer)
      | Turn_observation _ | Message_context -> true) in
  let decisions = List.map (fun item -> item, carried_delivery ~held item) carried in
  let sent = List.filter_map (function
    | _, Sent sent -> Some sent
    | _, Already_held -> None) decisions in
  let private_world =
    Option.exists Keeper_context_assembly.has_connector_personal_memory composed_context
  in
  let block_actions = List.filter_map (resume_block_action ~private_world) decisions in
  let rendered =
    sent |> rendered_messages
    |> List.map rendered_text
    |> String.concat resume_section_separator
    |> String.trim in
  let composed = held_of_carried carried in
  (* A context composed this turn supersedes what the session held under the
     same name. A whole carrier and the typed blocks name the same text, so
     each supersedes the other: after a turn that sent the whole carrier, the
     session's latest copy of every block is inside that carrier, not in an
     earlier block digest. World State sections and their whole
     [Dynamic_context] block stand in for each other the same way. A World
     State also replaces the previous one as a whole: after a turn that
     composed its sections, the sections the session holds as current are
     exactly those, so a section absent this turn goes out again when it
     returns, and a row that left a section's window is no longer named.
     A memory block replaces the facts the session held, however it was
     sent: a fact it does not list goes out again when it is listed again. *)
  let supersedes item (previous : Session_store.held_context) =
    match item.body, previous.context with
    | Memory_rows _,
      ( Session_store.Context_block Prompt_block_id.Memory_os_recall
      | Session_store.Context_memory_row _
      | Session_store.Context_carrier ) -> true
    | Memory_rows _,
      ( Session_store.Context_block
          Prompt_block_id.(
            Keeper_instructions | Active_goals | Direct_input_source | Completion_authority | Goals_awaiting_proof
            | Constitution_amendments | Available_skills | Temporal_summary | Dynamic_context | Librarian_working_context
            | Recalled_memory | Recalled_memory_status | Operator_note | Arrived_stimuli | Meter)
      | Session_store.Context_section _
      | Session_store.Context_section_row _
      | Session_store.Librarian_working_state
      | Session_store.Historical_task_reference | Session_store.Tool_result_receipts
      | Session_store.Codex_system_prompt ) -> false
    | World_state_sections _,
      ( Session_store.Context_section _
      | Session_store.Context_section_row _
      | Session_store.Context_block Prompt_block_id.Dynamic_context
      | Session_store.Context_carrier ) -> true
    | World_state_sections _,
      ( Session_store.Context_block
          Prompt_block_id.(
            Keeper_instructions | Active_goals | Direct_input_source | Completion_authority | Goals_awaiting_proof
            | Constitution_amendments | Available_skills | Temporal_summary | Memory_os_recall | Librarian_working_context | Recalled_memory
            | Recalled_memory_status | Operator_note | Arrived_stimuli | Meter)
      | Session_store.Context_memory_row _
      | Session_store.Librarian_working_state
      | Session_store.Historical_task_reference | Session_store.Tool_result_receipts
      | Session_store.Codex_system_prompt ) -> false
    | Whole_text, previous_context ->
      (not item.resent_when_held)
      && (match item.held.context, previous_context with
          | Session_store.Context_carrier,
            ( Session_store.Context_block _ | Session_store.Context_section _
            | Session_store.Context_section_row _ | Session_store.Context_memory_row _ )
          | Session_store.Context_block _, Session_store.Context_carrier -> true
          | Session_store.Context_block block, Session_store.Context_memory_row _ ->
            Prompt_block_id.equal block Prompt_block_id.Memory_os_recall
          | Session_store.Context_block block,
            (Session_store.Context_section _ | Session_store.Context_section_row _) ->
            Prompt_block_id.equal block Prompt_block_id.Dynamic_context
          | ( (( Session_store.Context_block _
               | Session_store.Context_section _
               | Session_store.Context_section_row _
               | Session_store.Context_memory_row _
               | Session_store.Context_carrier
               | Session_store.Librarian_working_state
               | Session_store.Historical_task_reference | Session_store.Tool_result_receipts
               | Session_store.Codex_system_prompt ) as current_context)
            , (( Session_store.Context_block _
               | Session_store.Context_section _
               | Session_store.Context_section_row _
               | Session_store.Context_memory_row _
               | Session_store.Context_carrier
               | Session_store.Librarian_working_state
               | Session_store.Historical_task_reference | Session_store.Tool_result_receipts
               | Session_store.Codex_system_prompt ) as previous_context) ) ->
            current_context = previous_context)
  in
  (* This operation-scoped observation is no longer current when a known
     renderer partition omits it. Retire only its held receipt, not the
     vendor's historical System bytes. An unavailable/unprojected partition
     does not prove absence. *)
  let direct_source_absent =
    match composed_context with
    | None -> false
    | Some assembly ->
      (match assembly.Keeper_context_assembly.system_prompt,
             Keeper_context_assembly.dynamic_context_sections assembly with
       | Some issued, Some sections ->
         not (List.exists (function
           | Keeper_context_assembly.Direct_input_source _ -> true
           | Current_norms _ | Skill_catalog _ | Active_goals _ | Goals_awaiting_proof _ -> false) issued.observations)
         && List.for_all (fun (section : Keeper_context_layers.section) ->
           match section.section_source with
           | Layer Direct_input_source | Unattributed Unprojected_input -> false
           | Layer (Active_goals | Goal_observations | Goals_awaiting_proof | Current_task
               | Approval_authority | Connected_surfaces | Namespace_state | Workspace_memory
               | Wiki | Shared_storage | Lane_updates | Autonomous_trigger | Scheduled_automation
               | Completion_authority | Task_cancellations | Work_events | Pending_mentions
               | Own_board_posts | Board_activity | Own_recent_actions | Recent_work | Fleet_messages)
           | Unattributed
               ( World_frame | Host_workspace_recall | Connector_personal_memory | Direct_turn
               | Direct_task | Direct_conversation | Direct_host_notes | Direct_turn_instructions ) ->
             true) sections
       | Some _, None | None, _ -> false)
  in
  let held_context =
    composed
    @ List.filter
        (fun previous ->
           not (direct_source_absent
                && previous.Session_store.context = Session_store.Context_block Prompt_block_id.Direct_input_source)
           && not (List.exists (fun item -> supersedes item previous) carried))
        held
  in
  let prompt =
    if rendered = "" then goal
    else String.concat resume_section_separator [rendered; goal] in
  { prompt; held_context; block_actions
  ; unchanged_sections = List.concat_map sent_unchanged sent
  ; partly_held_sections = List.concat_map (fun sent -> List.map fst (sent_held_rows sent)) sent }
;;

let resume_prompt ~goal ~held ~turn_observation ?composed_context
    ?(system_observations_in_developer = []) messages =
  Domain_pool_ref.submit_cpu_or_inline ~name:__FUNCTION__ (fun () ->
    compose_resume_prompt ~goal ~held ~turn_observation ~composed_context
      ~system_observations_in_developer messages)
;;

let last_tool_results messages =
  messages
  |> List.rev
  |> List.find_map (fun (message : Agent_core.Types.message) ->
    match message.role with
    | Tool ->
      Some
        (List.filter_map
           (function
             | Agent_core.Types.ToolResult { tool_use_id; content; content_blocks; outcome; json = _ } ->
               Some { Agent_core.Hooks.tool_use_id; content; outcome; content_blocks }
             | Agent_core.Types.Text _ | Agent_core.Types.Thinking _
             | Agent_core.Types.ReasoningDetails _ | Agent_core.Types.RedactedThinking _
             | Agent_core.Types.ToolUse _ | Agent_core.Types.ToolReference _ | Agent_core.Types.Image _ | Agent_core.Types.Document _
             | Agent_core.Types.Audio _ -> None)
           message.content)
    | System | User | Assistant -> None)
  |> Option.value ~default:[]
;;
