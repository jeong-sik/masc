(* See gemini_usage.mli for module rationale. *)

type t =
  { prompt : int
  ; candidates : int
  ; cached : int
  ; thoughts : int option
  ; tool_prompt : int option
  }

let none = { prompt = 0; candidates = 0; cached = 0; thoughts = None; tool_prompt = None }

let billed t : Types.api_usage option =
  let with_extra count extra =
    Json_util.checked_add_non_negative count (Option.value extra ~default:0)
  in
  match with_extra t.prompt t.tool_prompt, with_extra t.candidates t.thoughts with
  | Some input_tokens, Some output_tokens ->
    Some
      { input_tokens
      ; output_tokens
      ; cache_creation_input_tokens = 0
      ; cache_read_input_tokens = t.cached
      ; cost_usd = None
      }
  | None, _ | _, None -> None
;;

let total_mismatch t ~reported =
  match reported, billed t with
  | Some total, Some usage ->
    (match Json_util.checked_add_non_negative usage.input_tokens usage.output_tokens with
     | Some expected when not (Int.equal total expected) -> Some (expected, total)
     | Some _ | None -> None)
  | None, _ | _, None -> None
;;
