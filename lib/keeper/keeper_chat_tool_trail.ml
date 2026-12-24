(* See keeper_chat_tool_trail.mli for why a connector renders a turn's tools as
   one block instead of a message per call. *)

let subject_max_bytes = 72
(* A channel delivers the trail on the same message as the reply, and the reply
   is the part the reader asked for. *)
let default_max_rows = 8

(* Past this the padding costs more room than the alignment buys: a name like
   masc_keeper_delegate_status would indent every other row behind it. *)
let name_pad_max = 16

type call_view =
  { name : string
  ; args_base : string
  ; args_rev : string list
  }

type call =
  { mutable view : call_view
  ; mutable execution_id : Ids.Execution_id.t option (* of the result it got *)
  ; provider_name : string
  ; provider_call_id : string option
  ; provider_message_id : string option
  }

module Occurrence = struct
  type t = int * int
  let equal (left_scope, left_index) (right_scope, right_index) =
    left_scope = right_scope && left_index = right_index
  let hash = Hashtbl.hash
end

module Occurrence_table = Hashtbl.Make (Occurrence)

type audience = Operator | Channel

type t =
  { audience : audience
  ; by_occurrence : call Occurrence_table.t
  ; mutable rev_order : call list
  }

let make audience = { audience; by_occurrence = Occurrence_table.create 8; rev_order = [] }
let create () = make Operator
let for_channel () = make Channel

let occurrence_key (occurrence : Keeper_chat_events.tool_stream_occurrence) =
  occurrence.stream_scope, occurrence.block_index
;;

(* Keep each streamed fragment once. A snapshot replaces the earlier pieces. *)
let args_text view =
  match view.args_rev with
  | [] -> view.args_base
  | [delta] when String.equal view.args_base "" -> delta
  | reversed -> String.concat "" (view.args_base :: List.rev reversed)

let on_event t (event : Keeper_chat_events.keeper_chat_event) =
  match event with
  | Run_started _ ->
    (* Each run numbers its occurrences from the first. The calls of the runs
       before it stay in [rev_order]. *)
    Occurrence_table.reset t.by_occurrence
  | Tool_call_start { occurrence; tool_call_name; tool_call_id } ->
    let key = occurrence_key occurrence in
    if not (Occurrence_table.mem t.by_occurrence key)
    then begin
      let call = { view = {name = tool_call_name; args_base = ""; args_rev = []};
        execution_id = None; provider_name = tool_call_name; provider_call_id = tool_call_id;
        provider_message_id = occurrence.provider_message_id } in
      Occurrence_table.replace t.by_occurrence key call;
      t.rev_order <- call :: t.rev_order
    end
  | Tool_call_admitted { occurrence; tool_call_name; provider_tool_name; tool_call_id } ->
    (match Occurrence_table.find_opt t.by_occurrence (occurrence_key occurrence) with
     | None -> ()
     | Some call ->
       let view = call.view in
       let correlation_matches expected received = match expected, received with
         | Some expected, Some received -> String.equal expected received
         | Some _, None | None, Some _ | None, None -> true in
       if correlation_matches call.provider_call_id tool_call_id
          && correlation_matches call.provider_message_id occurrence.provider_message_id
          && String.equal call.provider_name provider_tool_name
          && (String.equal view.name call.provider_name || String.equal view.name tool_call_name)
       then call.view <- {view with name = tool_call_name})
  | (Tool_call_args _ | Tool_call_args_snapshot _ | Tool_call_end _)
    when t.audience = Channel -> ()
  | Tool_call_args { occurrence; delta; _ } ->
    (match Occurrence_table.find_opt t.by_occurrence (occurrence_key occurrence) with
     | None -> ()
     | Some _ when String.equal delta "" -> ()
     | Some call ->
       let view = call.view in
       call.view <- {view with args_rev = delta :: view.args_rev})
  | Tool_call_args_snapshot { occurrence; snapshot; _ } ->
    (match Occurrence_table.find_opt t.by_occurrence (occurrence_key occurrence) with
     | None -> ()
     | Some call ->
       let view = call.view in
       call.view <- {view with args_base = snapshot; args_rev = []})
  | Tool_call_end { occurrence; _ } ->
    (* Release fragment cells after the provider ends a call. This is only a
       storage change: later events still follow the existing rules. *)
    (match Occurrence_table.find_opt t.by_occurrence (occurrence_key occurrence) with
     | None -> ()
     | Some call ->
       let view = call.view in
       (match view.args_rev with
        | [] -> ()
        | _ -> call.view <- {view with args_base = args_text view; args_rev = []}))
  | Tool_result_ready { occurrence; execution_id; _ } ->
    (match Occurrence_table.find_opt t.by_occurrence (occurrence_key occurrence) with
     | None -> ()
     | Some call -> call.execution_id <- Some execution_id)
  | Keeper_chat_events.Text_message_end | Keeper_chat_events.Agent_core_stream_connected
  | Keeper_chat_events.Agent_core_stream_ping
  | Keeper_chat_events.Batch_bound _ | Keeper_chat_events.Text_message_start _
  | Keeper_chat_events.Text_delta _ | Keeper_chat_events.External_effect_completed _
  | Keeper_chat_events.Run_finished _ | Keeper_chat_events.Event_error _
  | Keeper_chat_events.Reply_details _ | Keeper_chat_events.Continuation_checkpoint _
  | Keeper_chat_events.Provider_retry_observed _
  | Keeper_chat_events.Agent_core_runtime_attempt_started _
  | Keeper_chat_events.Agent_core_stream_message_start _
  | Keeper_chat_events.Agent_core_stream_message_delta _
  | Keeper_chat_events.Agent_core_stream_message_stop _
  | Keeper_chat_events.Agent_core_content_block_start _
  | Keeper_chat_events.Agent_core_content_block_stop _ | Keeper_chat_events.Model_content_activity _
  | (Keeper_chat_events.Agent_core_thinking_delta _ | Keeper_chat_events.Agent_core_thinking_snapshot _)
  | Keeper_chat_events.Agent_core_thinking_signature_delta _
  | Keeper_chat_events.Agent_core_media_delta _
  | Keeper_chat_events.Agent_core_stream_protocol_error _
  | Keeper_chat_events.Native_tool_start _ | Keeper_chat_events.Native_tool_end (_, _)
  | Keeper_chat_events.Native_tool_progress (_, _) | Keeper_chat_events.Tool_approval_requested _
  | Keeper_chat_events.Tool_approval_settled _
  | Keeper_chat_events.Tool_transcript_committed _ | Keeper_chat_events.Link_block _
  | Keeper_chat_events.Attachment_emitted _ | Keeper_chat_events.Image_block _
  | Keeper_chat_events.Status_block _
  | Keeper_chat_events.Audio_block _ | Keeper_chat_events.Tool_context_block _ ->
    (* Every other chat event belongs to the reply the adapter is already
       delivering; this collector only holds the trail beside it. *)
    ()
;;

let calls t = List.rev t.rev_order
let call_count t = List.length t.rev_order

let executed_calls t =
  List.filter_map
    (fun call ->
       match call.execution_id with
       | None -> None
       | Some _ as execution_id ->
         Some
           { Keeper_chat_types.call_id = Option.value call.provider_call_id ~default:""
           ; execution_id
           ; call_name = call.view.name
           ; args = args_text call.view
           })
    (calls t)
;;

let execution_of_provider_call t ~call_id =
  match
    List.filter
      (fun call -> Option.equal String.equal call.provider_call_id (Some call_id))
      t.rev_order
  with
  | [ call ] -> call.execution_id
  | [] | _ :: _ :: _ -> None
;;

(* --- Subject: the one argument a reader identifies a call by --------------- *)

(* Ordered, not keyed by tool name: the same key means the same thing across
   tools, and a name table would need an entry per tool. *)
let subject_keys =
  [ "argv" (* Execute: the command that ran, without a shell *)
  ; "command" (* Execute: the command line a shell ran *)
  ; "cmd"
  ; "file_path" (* Read / Edit / Write *)
  ; "pattern" (* Grep: what it looked for, before where it looked *)
  ; "path"
  ; "query"
  ; "url"
  ; "target"
  ; "task_id"
  ; "goal_id"
  ; "agent_name" (* MASC agent/keeper tools: whose record was read *)
  ; "keeper_name"
  ; "post_id"
  ; "operation_id"
  ; "sha256"
  ; "title"
  ; "action"
  ; "status"
  ; "content"
  ]
;;

let rec value_text (json : Yojson.Safe.t) =
  match json with
  | `String s ->
    let s = String.trim s in
    if s = "" then None else Some s
  | `Int i -> Some (string_of_int i)
  | `Intlit s -> Some s
  | `Float f -> Some (Printf.sprintf "%g" f)
  | `Bool b -> Some (string_of_bool b)
  | `List items ->
    (* argv: show it the way it was run, not as JSON. *)
    (match List.filter_map value_text items with
     | [] -> None
     | parts -> Some (String.concat " " parts))
  | `Assoc _ as assoc ->
    let s = Yojson.Safe.to_string assoc in
    if String.equal s "{}" then None else Some s
  | `Null -> None
;;

(* A path is identified by its tail as much as its head, and '/' is always a
   UTF-8 boundary, so segments are the safe cut points. *)
let keep_path_tail s =
  let segments = List.rev (String.split_on_char '/' s) in
  let rec take kept len = function
    | [] -> kept
    | segment :: rest ->
      let len' = len + String.length segment + 1 in
      if len' > subject_max_bytes then kept else take (segment :: kept) len' rest
  in
  match take [] 1 segments with
  | [] -> None
  | kept -> Some ("…/" ^ String.concat "/" kept)
;;

(* Redact first. A cut can take the start of a URL's credentials or part of a
   known secret, and what is left no longer looks like either. *)
let shorten ~redact_text s =
  let flat = String_util.collapse_whitespace (redact_text s) in
  if String.length flat <= subject_max_bytes
  then flat
  else (
    match if String.contains flat '/' then keep_path_tail flat else None with
    | Some tail -> tail
    | None ->
      let head, _truncated =
        Keeper_text_processing.truncate_utf8_prefix ~max_bytes:(subject_max_bytes - 3) flat
      in
      head ^ "…")
;;

(* The keys above are a preference, not a gate. They name the argument that
   identifies a call best when the shape is known; when none of them is
   present, the whole argument object is still a better answer than nothing.

   It used to return [None] there, and [render_rows] drew the bare tool name.
   On one live keeper that was three of six calls: [keeper_tasks_audit
   {"limit":20}], [masc_agent_timeline {"agent_name":…,"limit":5,…}] and
   [masc_agent_card {}] all scrolled back as a name with no argument, so a turn
   that read a specific agent's timeline looked the same as one that read
   anything else. An empty object is the one case that legitimately says
   nothing, and [value_text] already answers [None] for it. *)
(* Objects whose own subject is one level down. [keeper_skill] takes an
   [identity] of {source_id, package_id, name}, and the whole-object fallback
   below spends the 72-cell budget on the envelope: the [name] value starts
   around byte 75 and is never reached, so two skills from one source read
   alike. Descending one level names the skill instead.

   Keys, not tool names, like the list above -- and the same shape
   [Tool_input_path.nested_object_keys] already uses for the same job. *)
let nested_subject_keys = [ "identity"; "reference"; "arguments"; "args" ]

(* Inside one of those, [name] is the subject. It is deliberately not in
   [subject_keys] above: seventeen tools declare a top-level [name] parameter
   and promoting it there would rename their rows too. One level down, inside
   an identity, the word means the one thing. *)
let nested_first_keys = [ "name" ]

let subject_of_assoc ~redact_text fields =
  let direct =
    List.find_map
      (fun key -> Option.bind (List.assoc_opt key fields) value_text)
      subject_keys
  in
  let nested () =
    List.find_map
      (fun key ->
        match List.assoc_opt key fields with
        | Some (`Assoc inner) ->
          List.find_map
            (fun inner_key ->
              Option.bind (List.assoc_opt inner_key inner) value_text)
            (nested_first_keys @ subject_keys)
        | Some _ | None -> None)
      nested_subject_keys
  in
  match (match direct with Some _ as found -> found | None -> nested ()) with
  | Some subject -> Some (shorten ~redact_text subject)
  | None ->
    (* Fields that carry no text are dropped first, so a blank value cannot
       become a name by riding along inside the object: [{"file_path":"   "}]
       still names nothing, the way it did when the key matched. *)
    (match
       List.filter (fun (_, value) -> Option.is_some (value_text value)) fields
     with
     | [] -> None
     | named -> Option.map (shorten ~redact_text) (value_text (`Assoc named)))
;;

(* What a result says, when it says it in a shape this workspace writes.

   Tool results share an envelope -- [ok] plus a payload -- and the payload's
   name is what differs: [error] when the call failed, [output] for a command,
   [content] for a read, [path] and [bytes_written] for a write. Measured on
   one keeper's newest hundred calls: 63 carried [output], 17 were not JSON at
   all, and the rest split across the others.

   [error] comes first because a call that failed says why before it says
   anything else. Like {!subject_keys} this is a preference and not a gate:
   a shape with none of these keys is still better named by its own text than
   by nothing, and the whole-object fallback below is what says it.

   The caller gets one short line. Callers that want the whole result read it
   from the surface that serves it; this is the line that goes in a row. *)
let result_keys = [ "error"; "output"; "content"; "path"; "detail"; "message" ]

let tool_result_digest ~redact_text ~result =
  let trimmed = String.trim result in
  if String.equal trimmed "" then None
  else (
    match Yojson.Safe.from_string trimmed with
    | `Assoc fields ->
      (match
         List.find_map
           (fun key -> Option.bind (List.assoc_opt key fields) value_text)
           result_keys
       with
       | Some text -> Some (shorten ~redact_text text)
       | None -> subject_of_assoc ~redact_text fields)
    | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `List _ | `Null ->
      value_text (Yojson.Safe.from_string trimmed) |> Option.map (shorten ~redact_text)
    | exception Yojson.Json_error _ ->
      (* Seventeen of that hundred were plain text, not JSON. The text is the
         result; it needs shortening, not parsing. *)
      Some (shorten ~redact_text trimmed))
;;

let tool_subject ~redact_text ~name:_ ~args =
  let trimmed = String.trim args in
  if String.equal trimmed ""
  then None
  else (
    match Yojson.Safe.from_string trimmed with
    | `Assoc fields -> subject_of_assoc ~redact_text fields
    | `String _ | `Int _ | `Intlit _ | `Float _ | `Bool _ | `List _ | `Null ->
      (* A tool whose whole argument is one scalar or array has no key to pick,
         so the argument is its own subject. Spelled out rather than left to a
         catch-all: a new Yojson variant should stop the build, not silently
         land here. *)
      Some (shorten ~redact_text trimmed)
    | exception Yojson.Json_error _ ->
      (* Arguments still streaming in, or a provider that does not send JSON.
         The fragment names the call better than nothing does. *)
      Some (shorten ~redact_text trimmed))
;;

(* --- Rendering ------------------------------------------------------------ *)

let call_subject view =
  tool_subject
    ~redact_text:Observability_redact.redact_text
    ~name:view.name
    ~args:(args_text view)
;;

let pad_to width s =
  let len = String.length s in
  if len >= width then s else s ^ String.make (width - len) ' '
;;

let render ?(max_rows = default_max_rows) t =
  match calls t with
  | [] -> None
  | all ->
    let total = List.length all in
    let shown = if total <= max_rows then all else List.filteri (fun i _ -> i < max_rows) all in
    let hidden = total - List.length shown in
    let name_width =
      List.fold_left (fun acc call -> max acc (String.length call.view.name)) 0 shown
      |> min name_pad_max
    in
    let last_row = List.length shown - 1 in
    let row index call =
      let branch = if index = last_row && hidden = 0 then "└" else "├" in
      let view = call.view in
      match call_subject view with
      | None -> Printf.sprintf "%s %s" branch view.name
      | Some subject ->
        Printf.sprintf
          "%s %s %s"
          branch
          (pad_to name_width view.name)
          subject
    in
    let rows = List.mapi row shown in
    let rows = if hidden > 0 then rows @ [ Printf.sprintf "└ 그 외 %d개" hidden ] else rows in
    Some (String.concat "\n" rows)
;;

let fenced ?max_rows t =
  Option.map (fun rows -> Printf.sprintf "```\n%s\n```" rows) (render ?max_rows t)
;;

let label t occurrence =
  Option.map
    (fun call ->
       let view = call.view in
       match call_subject view with
       | None -> view.name
       | Some subject ->
         Printf.sprintf "%s · %s" view.name subject)
    (Occurrence_table.find_opt t.by_occurrence (occurrence_key occurrence))
;;

