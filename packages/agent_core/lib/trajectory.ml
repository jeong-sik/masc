(** Trajectory — structured agent execution trace.

    Bridges AGENT_CORE {!Raw_trace} records into a higher-level execution model
    inspired by Deep Agents Harbor evaluation framework.

    A trajectory captures the full history of an agent run as a sequence
    of typed steps: Think, Act, Observe, Respond. This enables quantitative
    evaluation of agent behavior without replaying the run. *)

(* ── Tool call ──────────────────────────────────────────────── *)

type tool_call =
  { tool_use_id : string option
  ; source_seq : int option
  ; tool_name : string
  ; tool_input : Yojson.Safe.t
  ; tool_result : string option
  ; is_error : bool
  ; started_at : float
  ; finished_at : float option
  }

(* ── Step ───────────────────────────────────────────────────── *)

type step =
  | Think of
      { content : string
      ; ts : float
      }
  | Act of
      { tool_call : tool_call
      ; ts : float
      }
  | Observe of
      { content : string
      ; ts : float
      }
  | Respond of
      { content : string
      ; ts : float
      }

let step_ts = function
  | Think { ts; _ } | Act { ts; _ } | Observe { ts; _ } | Respond { ts; _ } -> ts
;;

(* ── Trajectory ─────────────────────────────────────────────── *)

type trajectory =
  { agent_name : string
  ; model : string
  ; prompt : string
  ; steps : step list
  ; started_at : float
  ; finished_at : float option
  ; success : bool
  ; error : string option
  }

(* ── Build from Raw_trace records ───────────────────────────── *)

(** Accumulator for pairing tool-start with tool-finish records. *)
type tool_acc =
  { name : string
  ; input : Yojson.Safe.t
  ; started_at : float
  ; source_seq : int
  }

module InvocationMap = Map.Make (struct
    type t = string * int * int
    let compare (id1, t1, p1) (id2, t2, p2) =
      let c = String.compare id1 id2 in
      if c <> 0
      then c
      else (
        let c = Int.compare t1 t2 in
        if c <> 0 then c else Int.compare p1 p2)
  end)

type parser_state =
  { p_agent_name : string
  ; p_model : string
  ; p_prompt : string
  ; p_started_at : float
  ; p_finished_at : float option
  ; p_success : bool
  ; p_error_msg : string option
  ; p_pending_tools : tool_acc list InvocationMap.t
  ; p_steps : step list
  }

let initial_state =
  { p_agent_name = "unknown"
  ; p_model = "unknown"
  ; p_prompt = ""
  ; p_started_at = 0.0
  ; p_finished_at = None
  ; p_success = true
  ; p_error_msg = None
  ; p_pending_tools = InvocationMap.empty
  ; p_steps = []
  }
;;

let tool_use_id_of_raw = function
  | Some id when String.trim id <> "" -> Some id
  | Some _ | None -> None
;;

let invocation_key (record : Raw_trace.record) =
  match tool_use_id_of_raw record.tool_use_id,
        record.tool_turn, record.tool_planned_index with
  | Some id, Some turn, Some planned_index -> Some (id, turn, planned_index)
  | _ -> None
;;

let of_raw_trace_records (records : Raw_trace.record list) : trajectory =
  let final_state =
    List.fold_left
      (fun st (r : Raw_trace.record) ->
         match r.record_type with
         | Run_started ->
           let p_prompt =
             match r.prompt with
             | Some p -> p
             | None -> st.p_prompt
           in
           let p_model =
             match r.model with
             | Some model -> model
             | None -> st.p_model
           in
           { st with p_agent_name = r.agent_name; p_model; p_started_at = r.ts; p_prompt }
         | Assistant_block ->
           (match r.block_kind with
            | Some ("thinking" | "reasoning_details" | "redacted_thinking") ->
              let content =
                match r.assistant_block with
                | Some (`Assoc fields)
                  when List.assoc_opt "observation" fields = Some (`String "withheld") ->
                  ""
                | Some json ->
                  (try Yojson.Safe.Util.(json |> member "content" |> to_string) with
                   | Yojson.Safe.Util.Type_error _ | Not_found ->
                     (try Yojson.Safe.Util.(json |> member "thinking" |> to_string) with
                      | Yojson.Safe.Util.Type_error _ | Not_found ->
                        Yojson.Safe.to_string json))
                | None -> ""
              in
              { st with p_steps = Think { content; ts = r.ts } :: st.p_steps }
            | Some "text" ->
              let content =
                match r.assistant_block with
                | Some json ->
                  (try Yojson.Safe.Util.(json |> member "text" |> to_string) with
                   | Yojson.Safe.Util.Type_error _ | Not_found ->
                     Yojson.Safe.to_string json)
                | None -> ""
              in
              { st with p_steps = Respond { content; ts = r.ts } :: st.p_steps }
            | Some "tool_use" -> st
            | _ -> st)
         | Tool_execution_started ->
           let tool_name = Option.value ~default:"unknown" r.tool_name in
           let tool_input = Option.value ~default:`Null r.tool_input in
           (match invocation_key r with
            | Some key ->
              let acc = { name = tool_name; input = tool_input; started_at = r.ts; source_seq = r.seq } in
              { st with
                p_pending_tools =
                  InvocationMap.update key
                    (function None -> Some [ acc ] | Some pending -> Some (acc :: pending))
                    st.p_pending_tools
              }
            | None ->
              let tool_call =
                { tool_use_id = tool_use_id_of_raw r.tool_use_id
                ; source_seq = Some r.seq
                ; tool_name
                ; tool_input
                ; tool_result = None
                ; is_error = false
                ; started_at = r.ts
                ; finished_at = None
                }
              in
              { st with p_steps = Act { tool_call; ts = r.ts } :: st.p_steps })
         | Tool_execution_finished ->
           let tool_use_id = tool_use_id_of_raw r.tool_use_id in
           let is_error = Option.value ~default:false r.tool_error in
           let tool_result = r.tool_result in
           let record_unmatched_finish () =
              let tool_name = Option.value ~default:"unknown" r.tool_name in
              let tc =
                { tool_use_id
                ; source_seq = None
                ; tool_name
                ; tool_input = `Null
                ; tool_result
                ; is_error
                ; started_at = r.ts
                ; finished_at = Some r.ts
                }
              in
              { st with p_steps = Act { tool_call = tc; ts = r.ts } :: st.p_steps }
           in
           (match invocation_key r with
            | None -> record_unmatched_finish ()
            | Some ((tool_use_id, _, _) as key) ->
              (match InvocationMap.find_opt key st.p_pending_tools with
               | Some [ acc ] ->
                 let tc =
                   { tool_use_id = Some tool_use_id
                   ; source_seq = Some acc.source_seq
                   ; tool_name = acc.name
                   ; tool_input = acc.input
                   ; tool_result
                   ; is_error
                   ; started_at = acc.started_at
                   ; finished_at = Some r.ts
                   }
                 in
                 let act_step = Act { tool_call = tc; ts = acc.started_at } in
                 let obs_steps =
                   match tool_result with
                   | Some result when result <> "" ->
                     [ Observe { content = result; ts = r.ts } ]
                   | _ -> []
                 in
                 { st with
                   p_steps = obs_steps @ (act_step :: st.p_steps)
                 ; p_pending_tools = InvocationMap.remove key st.p_pending_tools
                 }
               | Some _ | None -> record_unmatched_finish ()))
         | Native_tool_started | Native_tool_finished -> st
         | Run_finished ->
           let p_success, p_error_msg =
             match r.error with
             | Some e -> false, Some e
             | None -> st.p_success, st.p_error_msg
           in
           let st' = { st with p_finished_at = Some r.ts; p_success; p_error_msg } in
           (match r.final_text with
            | Some text when text <> "" ->
              let already_has_final =
                List.exists
                  (function
                    | Respond { content; _ } -> content = text
                    | Think _ | Act _ | Observe _ -> false)
                  st.p_steps
              in
              if not already_has_final
              then
                { st' with
                  p_steps = Respond { content = text; ts = r.ts } :: st'.p_steps
                }
              else st'
            | _ -> st')
         | Hook_invoked -> st)
      initial_state
      records
  in
  let pending_steps =
    InvocationMap.fold
      (fun (tool_use_id, _, _) pending steps ->
         List.fold_left
           (fun steps acc ->
              let tc =
                { tool_use_id = Some tool_use_id
                ; source_seq = Some acc.source_seq
                ; tool_name = acc.name
                ; tool_input = acc.input
                ; tool_result = None
                ; is_error = false
                ; started_at = acc.started_at
                ; finished_at = None
                }
              in
              Act { tool_call = tc; ts = acc.started_at } :: steps)
           steps pending)
      final_state.p_pending_tools
      final_state.p_steps
  in
  let sorted_steps =
    List.sort (fun a b -> Float.compare (step_ts a) (step_ts b)) pending_steps
  in
  { agent_name = final_state.p_agent_name
  ; model = final_state.p_model
  ; prompt = final_state.p_prompt
  ; steps = sorted_steps
  ; started_at = final_state.p_started_at
  ; finished_at = final_state.p_finished_at
  ; success = final_state.p_success
  ; error = final_state.p_error_msg
  }
;;
