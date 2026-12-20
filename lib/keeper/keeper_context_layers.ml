(** See [keeper_context_layers.mli] for the contract. *)

type layer_id =
  | Active_goals
  | Direct_input_source
  | Goal_observations
  | Goals_awaiting_proof
  | Current_task
  | Approval_authority
  | Connected_surfaces
  | Namespace_state
  | Workspace_memory
  | Wiki
  | Shared_storage
  | Lane_updates
  | Autonomous_trigger
  | Scheduled_automation
  | Completion_authority
  | Task_cancellations
  | Work_events
  | Pending_mentions
  | Own_board_posts
  | Board_activity
  | Own_recent_actions
  | Recent_work
  | Fleet_messages

(* Prefix-cache ordering: emit larger, more stable sections first so providers
   can reuse a longer shared prefix across cycles; highly volatile reactive
   signals stay later in the same user message. [Goal_observations] follows
   [Active_goals] so each Goal's latest review and measurement read next to
   the Goals they name, and [Goals_awaiting_proof] names the ones under proof
   right after. [Current_task] sits directly
   after them: the claimed task is standing context that changes on
   claim/release, not per cycle. [Own_board_posts] changes only when the
   keeper itself publishes, so it sits just ahead of the per-cycle reactive
   [Board_activity]. [Own_recent_actions] is a window that advances with recorded tool-call turns,
   so it cannot hold a stable prefix and sits behind the sections that can.
   [Fleet_messages] carries any keeper's broadcast, so it is the most
   fleet-volatile section and sits last. *)
let ordered =
  [ Active_goals
  ; Direct_input_source
  ; Goal_observations
  ; Goals_awaiting_proof
  ; Current_task
  ; Approval_authority
  ; Connected_surfaces
  ; Namespace_state
  ; Workspace_memory
  ; Wiki
  ; Shared_storage
  ; Lane_updates
  ; Autonomous_trigger
  ; Scheduled_automation
  ; Completion_authority
  ; Task_cancellations
  ; Work_events
  ; Pending_mentions
  ; Own_board_posts
  ; Board_activity
  ; Own_recent_actions
  ; Recent_work
  ; Fleet_messages
  ]
;;

(* Exhaustive over [layer_id]: adding a variant breaks this match at compile
   time, forcing both a position here and (via the [content_of] match at the
   call site) a rendering for the new layer. *)
let order_index = function
  | Active_goals -> 0
  | Direct_input_source -> 1
  | Goal_observations -> 2
  | Goals_awaiting_proof -> 3
  | Current_task -> 4
  | Approval_authority -> 5
  | Connected_surfaces -> 6
  | Namespace_state -> 7
  | Workspace_memory -> 8
  | Wiki -> 9
  | Shared_storage -> 10
  | Lane_updates -> 11
  | Autonomous_trigger -> 12
  | Scheduled_automation -> 13
  | Completion_authority -> 14
  | Task_cancellations -> 15
  | Work_events -> 16
  | Pending_mentions -> 17
  | Own_board_posts -> 18
  | Board_activity -> 19
  | Own_recent_actions -> 20
  | Recent_work -> 21
  | Fleet_messages -> 22
;;

type author =
  | Host_state
  | Outside_text

(* Exhaustive over [layer_id] (RFC §3.4): [Host_state] strictly for layers
   rendered purely from host-owned state (ids, counts, revisions, schedules).
   Any layer that can carry even one byte of external/keeper-authored text is
   [Outside_text]. *)
let author_of_layer = function
  | Goals_awaiting_proof
  | Approval_authority
  | Connected_surfaces
  | Namespace_state
  | Workspace_memory
  | Shared_storage
  | Lane_updates
  | Autonomous_trigger
  | Scheduled_automation -> Host_state
  | Active_goals
  | Direct_input_source
  | Goal_observations
  | Current_task
  | Wiki
  | Completion_authority
  | Task_cancellations
  | Work_events
  | Pending_mentions
  | Own_board_posts
  | Board_activity
  | Own_recent_actions
  | Recent_work
  | Fleet_messages -> Outside_text
;;

type unattributed =
  | World_frame | Host_workspace_recall | Connector_personal_memory | Direct_turn
  | Direct_task | Direct_conversation | Direct_host_notes | Direct_turn_instructions
  | Unprojected_input
type source = Layer of layer_id | Unattributed of unattributed
type resend_on_resume = Sent_when_changed | Sent_every_resume | Sent_with_other_sections
type section_rows =
  | Whole_section
  | Head_and_rows of { head : string; rows : string list; tail : string }
type span = { source : source; offset : int; bytes : int; sha256 : string; span_rows : section_rows }
type rendered = { text : string; spans : span list }
type prepared_content = { content_text : string; content_sha256 : string; content_rows : section_rows }
type section = { section_source : source; section_text : string; section_rows : section_rows }

let hash text = Agent_core_sha256.(digest_string text |> to_hex)
let prepare_content text = {content_text=text;content_sha256=hash text;content_rows=Whole_section}
let prepare_rows ~head ~rows ~tail =
  let content_text = head ^ String.concat "" rows ^ tail in
  let content_rows = match rows with
    | [] -> Whole_section
    | _ :: _ -> Head_and_rows { head; rows; tail } in
  {content_text;content_sha256=hash content_text;content_rows}
let text rendered = rendered.text
let prepared_span source offset content =
  {source;offset;bytes=String.length content.content_text;sha256=content.content_sha256;
   span_rows=content.content_rows}
let make_span source offset text =
  prepared_span source offset (prepare_content text)
let unattributed reason text =
  { text; spans = [make_span (Unattributed reason) 0 text] }
let singleton layer text =
  { text; spans = [make_span (Layer layer) 0 text] }
let contains_source source rendered = List.exists (fun span -> span.source = source) rendered.spans
let partition_source source rendered =
  let selected, remaining = List.partition (fun span -> span.source = source) rendered.spans in
  let project spans =
    let buffer = Buffer.create (String.length rendered.text) in
    let spans = List.map (fun span ->
      let offset = Buffer.length buffer in
      Buffer.add_substring buffer rendered.text span.offset span.bytes;
      {span with offset}) spans in
    {text = Buffer.contents buffer; spans} in
  project selected, project remaining
let partition_layer layer = partition_source (Layer layer)
let author_of_source = function
  | Layer layer -> author_of_layer layer
  | Unattributed (World_frame | Host_workspace_recall) -> Host_state
  | Unattributed
      ( Connector_personal_memory | Direct_turn | Direct_task | Direct_conversation
      | Direct_host_notes | Direct_turn_instructions | Unprojected_input ) -> Outside_text
let partition_by_author rendered =
  let host_spans, outside_spans =
    List.partition
      (fun span ->
         match author_of_source span.source with
         | Host_state -> true
         | Outside_text -> false)
      rendered.spans
  in
  let project spans =
    let buffer = Buffer.create (String.length rendered.text) in
    let spans =
      List.map
        (fun span ->
           let offset = Buffer.length buffer in
           Buffer.add_substring buffer rendered.text span.offset span.bytes;
           { span with offset })
        spans
    in
    { text = Buffer.contents buffer; spans }
  in
  project host_spans, project outside_spans
let append_unattributed rendered reason suffix =
  { text = rendered.text ^ suffix;
    spans = rendered.spans @ [make_span (Unattributed reason) (String.length rendered.text) suffix] }
let prepend_prepared_unattributed reason prefix rendered =
  { text = prefix.content_text ^ rendered.text;
    spans = prepared_span (Unattributed reason) 0 prefix ::
      List.map (fun span -> {span with offset = span.offset + String.length prefix.content_text}) rendered.spans }
let prepend_unattributed reason prefix rendered =
  prepend_prepared_unattributed reason (prepare_content prefix) rendered
let assemble_prepared ~content_of =
  let buffer = Buffer.create 256 in
  let spans = List.filter_map (fun layer ->
    match content_of layer with
    | None -> None
    | Some content ->
      let span = prepared_span (Layer layer) (Buffer.length buffer) content in
      Buffer.add_string buffer content.content_text;
      Some span) ordered in
  { text = Buffer.contents buffer; spans }
let assemble ~content_of =
  assemble_prepared ~content_of:(fun layer -> Option.map prepare_content (content_of layer))

let layer_name = function
  | Active_goals -> "active_goals"
  | Direct_input_source -> "direct_input_source"
  | Goal_observations -> "goal_observations"
  | Goals_awaiting_proof -> "goals_awaiting_proof"
  | Current_task -> "current_task"
  | Approval_authority -> "approval_authority"
  | Connected_surfaces -> "connected_surfaces"
  | Namespace_state -> "namespace_state"
  | Workspace_memory -> "workspace_memory"
  | Wiki -> "wiki"
  | Shared_storage -> "shared_storage"
  | Lane_updates -> "lane_updates"
  | Autonomous_trigger -> "autonomous_trigger"
  | Scheduled_automation -> "scheduled_automation"
  | Completion_authority -> "completion_authority"
  | Task_cancellations -> "task_cancellations"
  | Work_events -> "work_events"
  | Pending_mentions -> "pending_mentions"
  | Own_board_posts -> "own_board_posts"
  | Board_activity -> "board_activity"
  | Own_recent_actions -> "own_recent_actions"
  | Recent_work -> "recent_work"
  | Fleet_messages -> "fleet_messages"

let unattributed_name = function
  | World_frame -> "world_frame"
  | Host_workspace_recall -> "host_workspace_recall"
  | Connector_personal_memory -> "connector_personal_memory"
  | Direct_turn -> "direct_turn"
  | Direct_task -> "direct_task"
  | Direct_conversation -> "direct_conversation"
  | Direct_host_notes -> "direct_host_notes"
  | Direct_turn_instructions -> "direct_turn_instructions"
  | Unprojected_input -> "unprojected_input"

let source_name = function
  | Layer layer -> layer_name layer
  | Unattributed reason -> unattributed_name reason

let all_unattributed =
  [ World_frame; Host_workspace_recall; Connector_personal_memory; Direct_turn
  ; Direct_task; Direct_conversation; Direct_host_notes; Direct_turn_instructions
  ; Unprojected_input ]

let source_of_name name =
  List.map (fun layer -> Layer layer) ordered
  @ List.map (fun reason -> Unattributed reason) all_unattributed
  |> List.find_opt (fun source -> String.equal (source_name source) name)

(* See the mli. The per-turn inbox layers carry rows delivered only for this
   turn (Board and authority events, schedule-store attention rows, work
   events) and the trigger says why this turn ran, so a repeat of their bytes
   is a new arrival. A work event row is one sentence about the Work and two
   events can read the same.
   [Pending_mentions] repeats unacked mentions across turns until replied to,
   so it stays [Sent_when_changed] with row-level [Head_and_rows] framing
   (RFC §3.4) and resumes omit rows the session already holds.
   [Goals_awaiting_proof] is sent every resume as its block is
   ({!Prompt_block_id.resent_when_held}): a Goal's phase moves between resumes.
   Every other layer projects state that holds until it changes. A direct
   turn's pieces, and a whole dynamic context the renderer did not partition
   into layers ([Unprojected_input]), keep the class the whole
   [Dynamic_context] block has ({!Prompt_block_id.resent_when_held}). *)
let resend_on_resume = function
  | Layer
      ( Active_goals | Direct_input_source | Goal_observations | Current_task | Approval_authority | Connected_surfaces
      | Namespace_state | Workspace_memory | Wiki | Shared_storage | Lane_updates
      | Pending_mentions | Own_board_posts | Own_recent_actions | Recent_work | Fleet_messages )
  | Unattributed
      ( Host_workspace_recall | Direct_turn | Direct_task | Direct_conversation
      | Direct_host_notes | Direct_turn_instructions | Unprojected_input ) ->
    Sent_when_changed
  | Layer
      ( Goals_awaiting_proof | Autonomous_trigger | Scheduled_automation | Completion_authority
      | Task_cancellations | Work_events | Board_activity ) ->
    Sent_every_resume
  | Unattributed Connector_personal_memory -> Sent_every_resume
  | Unattributed World_frame -> Sent_with_other_sections

let sections rendered =
  List.map
    (fun span ->
       { section_source = span.source
       ; section_text = String.sub rendered.text span.offset span.bytes
       ; section_rows = span.span_rows
       })
    rendered.spans

let receipt_to_json rendered =
  let source_json = function
    | Layer layer -> `Assoc ["kind", `String "layer"; "layer", `String (layer_name layer)]
    | Unattributed reason ->
      `Assoc ["kind", `String "unattributed"; "reason", `String (unattributed_name reason)] in
  `Assoc ["schema", `String "masc.dynamic-context-partition.v1";
    "scope", `String "renderer_raw_utf8_not_delivery";
    "bytes", `Int (String.length rendered.text); "sha256", `String (hash rendered.text);
    "spans", `List (List.map (fun span -> `Assoc ["source", source_json span.source;
      "offset", `Int span.offset; "bytes", `Int span.bytes; "sha256", `String span.sha256]) rendered.spans)]
