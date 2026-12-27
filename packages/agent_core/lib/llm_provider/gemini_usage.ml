(* See gemini_usage.mli for module rationale. *)

type t =
  { prompt : int
  ; candidates : int
  ; cached : int
  ; thoughts : int option
  ; tool_prompt : int option
  }

let none = { prompt = 0; candidates = 0; cached = 0; thoughts = None; tool_prompt = None }

let billed t : Types.api_usage =
  let with_extra count extra =
    Json_util.saturating_add_non_negative count (Option.value extra ~default:0)
  in
  { input_tokens = with_extra t.prompt t.tool_prompt
  ; output_tokens = with_extra t.candidates t.thoughts
  ; cache_creation_input_tokens = 0
  ; cache_read_input_tokens = t.cached
  ; cost_usd = None
  }
;;

let total_mismatch t ~reported =
  let usage = billed t in
  let expected =
    Json_util.saturating_add_non_negative usage.input_tokens usage.output_tokens
  in
  match reported with
  | Some total when not (Int.equal total expected) -> Some (expected, total)
  | Some _ | None -> None
;;
