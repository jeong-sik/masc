module Layers = Keeper_context_layers
module Assembly = Keeper_context_assembly
module Types = Agent_core.Types

type t =
  { issued : string
  ; outside : Types.message option
  ; reduced_dynamic : Turn_record.prompt_block option
  }

(* The pipeline keeps this metadata on the historical outside message.
   Include the entire carrier in the binding: a detached stamp on edited or
   shortened text must never hide a fresh announcement. The section includes
   the producer's message ids, so equal prose on a new event is still new. *)
let key = "masc.fleet_messages.v1"
let binding section_digest text = Agent_core_sha256.hex (section_digest ^ text)

let single_text = function
  | [ Types.Text text ] -> Some text
  | [] | _ :: _ :: _
  | [ (Thinking _ | ReasoningDetails _ | RedactedThinking _ | ToolReference _
      | ToolUse _ | ToolResult _ | Image _ | Document _ | Audio _) ] -> None
;;

let already_held section_digest (message : Types.message) =
  message.origin = Historical_system_context && message.role = User
  && message.name = None && message.tool_call_id = None
  && Llm_provider.Message_origin_lowering.is_historical_outside_context message
  && match List.filter_map (fun (k, v) -> if String.equal k key then Some v else None)
             message.metadata, single_text message.content with
     | [ `String digest ], Some text -> String.equal digest (binding section_digest text)
     | _ -> false
;;

let fleet_section assembly =
  let open Option.Syntax in
  let* partition = assembly.Assembly.dynamic_context_partition in
  let* sections = Assembly.dynamic_context_sections assembly in
  let* section =
    List.find_opt (fun (s : Layers.section) ->
      s.section_source = Layer Fleet_messages) sections
  in
  match section.section_rows with
  | Whole_section -> None
  | Head_and_rows _ ->
    let dynamic = List.filter (fun (id, _) ->
      Prompt_block_id.equal id Prompt_block_id.Dynamic_context) assembly.blocks in
    (match dynamic with
     | [ _ ] -> Some (partition, Agent_core_sha256.hex section.section_text)
     | [] | _ :: _ :: _ -> None)
;;

let omit_list assembly partition =
  let _, remaining = Layers.partition_layer Fleet_messages partition in
  let text = Layers.text remaining in
  let blocks = List.map (fun (id, original) ->
    if Prompt_block_id.equal id Dynamic_context then id, text else id, original)
      assembly.Assembly.blocks in
  (* Any pre-existing prefix belongs exclusively to the host channel. *)
  let reduced =
    Assembly.assemble ~dynamic_context_partition:(Some remaining)
      ~existing_extra_system_context:None ~blocks
  in
  let _, outside = Assembly.split_outside_context reduced in
  outside, { Turn_record.block = Dynamic_context; bytes = String.length text; digest = Agent_core_sha256.hex text }
;;

let project ~assembly messages =
  let in_tail (m : Types.message) = m.origin = System_context || m.origin = Recovery_instruction in
  match fleet_section assembly with
  | None -> messages, None
  | Some (partition, digest) ->
    let rec walk rev = function
      | [] -> messages, None
      | (m : Types.message) :: rest
        when m.origin = Outside_context
             && not (Runtime_model_input_tail_window.is_compaction_anchor m) ->
        (match snd (Assembly.split_outside_context assembly) with
         | Some issued
           when m.role = User && m.name = None && m.tool_call_id = None
                && m.metadata = [] && m.content = [ Text issued ] && List.for_all in_tail rest ->
           let outside, reduced_dynamic =
             if List.exists (already_held digest) rev then
               let remaining, block = omit_list assembly partition in
               Option.map (fun value -> { m with content = [ Text value ] }) remaining,
               Some block
             else
               Some { m with metadata = [ key, `String (binding digest issued) ] }, None
           in
           let tail = match outside with None -> rest | Some row -> row :: rest in
           List.rev_append rev tail, Some { issued; outside; reduced_dynamic }
         | Some _ | None -> messages, None)
      | m :: rest -> walk (m :: rev) rest
    in
    walk [] messages
;;

let outside_present t = Option.is_some t.outside

let prompt_blocks t blocks =
  match t.reduced_dynamic with
  | None -> blocks
  | Some replacement ->
    List.map (fun (block : Turn_record.prompt_block) ->
      if Prompt_block_id.equal block.block Dynamic_context then replacement else block)
      blocks
;;

let matches_outside t ~issued message =
  String.equal t.issued issued && Option.exists (( = ) message) t.outside
;;

let is_outside_carrier (message : Types.message) =
  message.origin = Outside_context && message.role = User
  && message.name = None && message.tool_call_id = None
  && Option.is_some (single_text message.content)
  && match message.metadata with
     | [] -> true
     | [ name, `String value ] -> String.equal name key && Result.is_ok (Agent_core_sha256.of_hex value)
     | _ -> false
;;
