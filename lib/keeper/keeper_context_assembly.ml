type unattributed = Existing_prefix | Separator
type kind = Block of Prompt_block_id.t | Unattributed of unattributed
type subpartition = Not_applicable | Unavailable | Issued of Yojson.Safe.t
type span =
  { kind : kind
  ; offset : int
  ; bytes : int
  ; sha256 : string
  ; subpartition : subpartition
  }
type receipt =
  { bytes : int
  ; sha256 : string
  ; spans : span list
  }
type system_observation =
  | Current_norms of string
  | Skill_catalog of string
  | Active_goals of string
  | Direct_input_source of string
  | Goals_awaiting_proof of string

let observation_block = function
  | Current_norms text -> Prompt_block_id.Constitution_amendments, text
  | Skill_catalog text -> Prompt_block_id.Available_skills, text
  | Active_goals text -> Prompt_block_id.Active_goals, text
  | Direct_input_source text -> Prompt_block_id.Direct_input_source, text
  | Goals_awaiting_proof text -> Prompt_block_id.Goals_awaiting_proof, text

type proof_state = { proof_text : string }

let issue_proof_state partition =
  let sections = Keeper_context_layers.sections partition
    |> List.filter (fun (section : Keeper_context_layers.section) ->
        section.section_source =
          Keeper_context_layers.Layer Keeper_context_layers.Goals_awaiting_proof) in
  match sections with
  | [section] ->
    (match section.section_text with
     | "" -> None
     | text -> Some { proof_text = Inference_utils.sanitize_text_utf8 text })
  | [] | _ :: _ :: _ -> None
;;

type admitted_source = { source_text : string }

let issue_admitted_source layer =
  let sections = Keeper_context_layers.sections layer
    |> List.filter (fun (section : Keeper_context_layers.section) ->
        section.section_source =
          Keeper_context_layers.Layer Keeper_context_layers.Direct_input_source) in
  match sections with
  | [ (_ : Keeper_context_layers.section) ] ->
    (match Keeper_context_layers.text layer with
     | "" -> None
     | text -> Some { source_text = Inference_utils.sanitize_text_utf8 text })
  | [] | _ :: _ :: _ -> None
;;

type system_prompt =
  { base_text : string
  ; observations : system_observation list
  ; text : string
  ; partition : receipt
  }
type memory_block =
  { memory_head : string
  ; memory_rows : (string * string) list
  ; memory_tail : string
  }

type t =
  { extra_system_context : string option
  ; blocks : (Prompt_block_id.t * string) list
  ; receipt : receipt option
  ; dynamic_context_partition : Keeper_context_layers.rendered option
  ; memory_block : memory_block option
  ; system_prompt : system_prompt option
  ; proof_state : proof_state option
  ; admitted_source : admitted_source option
  }

let with_proof_state proof_state assembly = { assembly with proof_state }
let with_admitted_source admitted_source assembly = { assembly with admitted_source }

let memory_block_text { memory_head; memory_rows; memory_tail } =
  memory_head ^ String.concat "" (List.map snd memory_rows) ^ memory_tail
;;

let with_memory_block memory_block assembly =
  let divides (block : memory_block) text =
    let ids = List.map fst block.memory_rows in
    List.compare_lengths (List.sort_uniq String.compare ids) ids = 0
    && String.equal text (memory_block_text block)
  in
  let issued =
    List.filter
      (fun (id, _) -> Prompt_block_id.equal id Prompt_block_id.Memory_os_recall)
      assembly.blocks
  in
  let memory_block =
    match memory_block, issued with
    | Some block, [ (_, text) ] when divides block text -> Some block
    | Some _, ([] | [ _ ] | _ :: _ :: _) | None, _ -> None
  in
  { assembly with memory_block }
;;

let block_separator = "\n\n"

let assemble ~dynamic_context_partition ~existing_extra_system_context ~blocks =
  let buffer = Buffer.create 128 in
  let spans = ref [] in
  let present = ref false in
  let append kind text =
    let subpartition = match kind, dynamic_context_partition with
      | Block Prompt_block_id.Dynamic_context, Some rendered
        when String.equal text (Keeper_context_layers.text rendered) ->
        Issued (Keeper_context_layers.receipt_to_json rendered)
      | Block Prompt_block_id.Dynamic_context, _ -> Unavailable
      | ((Block (Prompt_block_id.Keeper_instructions | Prompt_block_id.Active_goals | Prompt_block_id.Direct_input_source
          | Prompt_block_id.Completion_authority | Prompt_block_id.Goals_awaiting_proof
          | Prompt_block_id.Constitution_amendments | Prompt_block_id.Available_skills)
         | Unattributed _), _)
      | (Block (Prompt_block_id.Temporal_summary), _)
      | (Block (Prompt_block_id.Memory_os_recall), _)
      | (Block (Prompt_block_id.Librarian_working_context), _)
      | (Block (Prompt_block_id.Recalled_memory), _)
      | (Block (Prompt_block_id.Recalled_memory_status), _)
      | (Block (Prompt_block_id.Operator_note), _)
      | (Block (Prompt_block_id.Arrived_stimuli), _)
      | (Block (Prompt_block_id.Meter), _) -> Not_applicable in
    spans :=
      { kind
      ; offset = Buffer.length buffer
      ; bytes = String.length text
      ; sha256 = Agent_core_sha256.hex text
      ; subpartition
      } :: !spans;
    Buffer.add_string buffer text
  in
  Option.iter
    (fun prefix ->
       present := true;
       append (Unattributed Existing_prefix) prefix)
    existing_extra_system_context;
  List.iter
    (fun (block, text) ->
       if !present then append (Unattributed Separator) block_separator;
       append (Block block) text;
       present := true)
    blocks;
  let dynamic_context_partition =
    match dynamic_context_partition with
    | Some rendered
      when List.exists
             (fun (block, text) ->
                Prompt_block_id.equal block Prompt_block_id.Dynamic_context
                && String.equal text (Keeper_context_layers.text rendered))
             blocks -> Some rendered
    | Some _ | None -> None
  in
  if not !present
  then
    { extra_system_context = None
    ; blocks
    ; receipt = None
    ; dynamic_context_partition
    ; memory_block = None
    ; system_prompt = None
    ; proof_state = None
    ; admitted_source = None
    }
  else
    let text = Buffer.contents buffer in
    { extra_system_context = Some text
    ; blocks
    ; receipt =
        Some { bytes = String.length text; sha256 = Agent_core_sha256.hex text; spans = List.rev !spans }
    ; dynamic_context_partition
    ; memory_block = None
    ; system_prompt = None
    ; proof_state = None
    ; admitted_source = None
    }
;;

let existing_prefix assembly =
  match assembly.extra_system_context, assembly.receipt with
  | Some carrier, Some receipt ->
    (match receipt.spans with
      | { kind = Unattributed Existing_prefix; offset; bytes; _ } :: _ ->
        Some (String.sub carrier offset bytes)
       | ({ kind = Block _ | Unattributed Separator; _ } :: _) | [] -> None)
  | None, _ | Some _, None -> None
;;

let split_block block assembly =
  let wanted (id, _) = Prompt_block_id.equal id block in
  match List.filter wanted assembly.blocks, assembly.extra_system_context, assembly.receipt with
  | [ (_, text) ], Some _, Some _ ->
    let rest =
      assemble ~dynamic_context_partition:assembly.dynamic_context_partition
        ~existing_extra_system_context:(existing_prefix assembly)
        ~blocks:(List.filter (fun block -> not (wanted block)) assembly.blocks)
    in
    Some
      ( with_memory_block assembly.memory_block
          { rest with
            system_prompt = assembly.system_prompt
          ; proof_state = assembly.proof_state
          ; admitted_source = assembly.admitted_source
          }
      , text )
  | ([] | _ :: _ :: _), _, _ | [ _ ], None, _ | [ _ ], Some _, None -> None
;;

let with_system_observations ~base_text ~observations assembly =
  let blocks = List.map observation_block observations in
  if List.length (List.sort_uniq (fun (left, _) (right, _) -> compare left right) blocks)
     <> List.length blocks then invalid_arg "duplicate System observation kind";
  let issued = assemble ~dynamic_context_partition:None
      ~existing_extra_system_context:(Some base_text)
      ~blocks in
  let system_prompt = match issued.extra_system_context, issued.receipt with
    | Some text, Some partition -> Some {base_text; observations; text; partition}
    | Some _, None | None, _ -> assert false in
  { assembly with system_prompt }
;;

let logical_blocks assembly =
  (match assembly.system_prompt with
   | None -> []
   | Some issued -> List.map observation_block issued.observations)
  @ assembly.blocks
;;

let issued_system_blocks assembly =
  match assembly.system_prompt with
  | None -> []
  | Some issued ->
    let observations = List.map observation_block issued.observations in
    match issued.base_text with
    | "" -> observations
    | text -> (Prompt_block_id.Keeper_instructions, text) :: observations
;;

let effective_system_prompt ~base_text assembly =
  match assembly.system_prompt with None -> base_text | Some issued -> issued.text
;;

let connector_personal_memory = Keeper_context_layers.Unattributed Connector_personal_memory

let has_connector_personal_memory assembly =
  Option.exists (Keeper_context_layers.contains_source connector_personal_memory)
    assembly.dynamic_context_partition
;;

let without_connector_personal_memory assembly =
  match assembly.dynamic_context_partition with
  | None -> assembly
  | Some partition when Keeper_context_layers.contains_source connector_personal_memory partition ->
      let _, public = Keeper_context_layers.partition_source connector_personal_memory partition in
      let blocks = List.map (fun (id, text) ->
        if Prompt_block_id.equal id Dynamic_context
        then id, Keeper_context_layers.text public
        else id, text) assembly.blocks in
      let capture = assemble ~dynamic_context_partition:(Some public)
        ~existing_extra_system_context:(existing_prefix assembly) ~blocks in
      with_memory_block assembly.memory_block
        { capture with system_prompt = assembly.system_prompt
        ; proof_state = assembly.proof_state
        ; admitted_source = assembly.admitted_source }
  | Some _ -> assembly
;;

let system_prompt_override ~previous assembly =
  match assembly.system_prompt with
  | None | Some {observations = []; _} -> previous
  | Some ({observations = _ :: _; _} as issued) -> Some issued.text
;;

let dynamic_context_sections assembly =
  match Option.map Keeper_context_layers.sections assembly.dynamic_context_partition with
  | None | Some [] -> None
  | Some sections ->
    let sources =
      List.map
        (fun (section : Keeper_context_layers.section) ->
           section.Keeper_context_layers.section_source)
        sections
    in
    let compare_source a b =
      String.compare
        (Keeper_context_layers.source_name a)
        (Keeper_context_layers.source_name b)
    in
    if List.length (List.sort_uniq compare_source sources) = List.length sources
    then Some sections
    else None
;;

let blocks_for_carrier assembly text =
  let rec unique_blocks seen = function
    | [] -> true
    | (block, _) :: rest ->
      not (List.exists (Prompt_block_id.equal block) seen)
      && unique_blocks (block :: seen) rest
  in
  match assembly.extra_system_context, assembly.receipt with
  | Some issued, Some receipt
    when String.equal issued text
         && unique_blocks [] assembly.blocks
         && not
              (List.exists
                 (fun (span : span) ->
                    match span.kind with
                    | Unattributed Existing_prefix -> true
                    | Block _ | Unattributed Separator -> false)
                 receipt.spans) -> Some assembly.blocks
  | Some _, Some _ | Some _, None | None, _ -> None
;;

let block_author = function
  | Prompt_block_id.Keeper_instructions
  | Prompt_block_id.Goals_awaiting_proof
  | Prompt_block_id.Constitution_amendments
  | Prompt_block_id.Available_skills
  | Prompt_block_id.Temporal_summary
  | Prompt_block_id.Recalled_memory_status
  | Prompt_block_id.Meter -> Keeper_context_layers.Host_state
  | Prompt_block_id.Active_goals
  | Prompt_block_id.Direct_input_source
  | Prompt_block_id.Completion_authority
  | Prompt_block_id.Memory_os_recall
  | Prompt_block_id.Librarian_working_context
  | Prompt_block_id.Recalled_memory
  | Prompt_block_id.Operator_note
  | Prompt_block_id.Arrived_stimuli
  | Prompt_block_id.Dynamic_context -> Keeper_context_layers.Outside_text
;;

let split_outside_context assembly =
  let existing_prefix =
    match assembly.extra_system_context, assembly.receipt with
    | Some carrier, Some receipt ->
      (match receipt.spans with
       | { kind = Unattributed Existing_prefix; offset; bytes; _ } :: _ ->
         Some (String.sub carrier offset bytes)
       | ({ kind = Block _ | Unattributed Separator; _ } :: _) | [] -> None)
    | Some _, None | None, (Some _ | None) -> None
  in
  let host_parts = ref (Option.to_list existing_prefix) in
  let outside_parts = ref [] in
  let add_non_empty target text =
    if String.trim text <> "" then target := text :: !target
  in
  List.iter
    (fun (block, text) ->
       let handled_dynamic =
         if Prompt_block_id.equal block Prompt_block_id.Dynamic_context
         then
           (match assembly.dynamic_context_partition with
            | Some rendered
              when String.equal text (Keeper_context_layers.text rendered) ->
              let host_rendered, outside_rendered =
                Keeper_context_layers.partition_by_author rendered
              in
              add_non_empty host_parts (Keeper_context_layers.text host_rendered);
              add_non_empty outside_parts (Keeper_context_layers.text outside_rendered);
              true
            | Some _ | None -> false)
         else false
       in
       if not handled_dynamic
       then
         match block_author block with
         | Keeper_context_layers.Host_state -> add_non_empty host_parts text
         | Keeper_context_layers.Outside_text -> add_non_empty outside_parts text)
    assembly.blocks;
  let join parts =
    match List.rev !parts with
    | [] -> None
    | xs -> Some (String.concat "\n\n" xs)
  in
  join host_parts, join outside_parts
;;

type split_request_context_presence =
  { system_context_present : bool
  ; outside_context_present : bool
  }

let split_request_context_presence assembly =
  let host_ctx, outside_ctx = split_outside_context assembly in
  { system_context_present = Option.is_some host_ctx
  ; outside_context_present = Option.is_some outside_ctx
  }
;;

let receipt_to_json (receipt : receipt) =
  let span_to_json (span : span) =
    let kind =
      match span.kind with
      | Block block ->
        `Assoc [ "kind", `String "block"; "block", `String (Prompt_block_id.to_string block) ]
      | Unattributed reason ->
        `Assoc
          [ "kind", `String "unattributed"
          ; "reason", `String (match reason with Existing_prefix -> "existing_prefix" | Separator -> "separator")
          ]
    in
    `Assoc
      [ "source", kind
      ; "offset", `Int span.offset
      ; "bytes", `Int span.bytes
      ; "sha256", `String span.sha256
      ; "subpartition", (match span.subpartition with
          | Not_applicable -> `Assoc ["status", `String "not_applicable"]
          | Unavailable -> `Assoc ["status", `String "unavailable"]
          | Issued receipt -> `Assoc ["status", `String "verified"; "partition", receipt])
      ]
  in
  `Assoc
    [ "schema", `String "masc.logical-context-partition.v2"
    ; "scope", `String "assembled_raw_utf8_before_message_or_ipc_encoding"
    ; "bytes", `Int receipt.bytes
    ; "sha256", `String receipt.sha256
    ; "spans", `List (List.map span_to_json receipt.spans)
    ]
;;

let system_partition_to_json partition =
  `Assoc ["carrier", `String "system_prompt";
    "scope", `String "canonical_issued_system_prompt_before_transport_projection";
    "partition", receipt_to_json partition]
;;

let system_prompt_receipt_to_json issued = system_partition_to_json issued.partition

let verifies_system_blocks ~text ~receipt ~base_text blocks =
  let issued = assemble ~dynamic_context_partition:None
      ~existing_extra_system_context:(Some base_text) ~blocks in
  match issued.extra_system_context, issued.receipt with
  | Some rendered, Some partition ->
    String.equal text rendered && Yojson.Safe.equal receipt (system_partition_to_json partition)
  | Some _, None | None, _ -> false
;;
