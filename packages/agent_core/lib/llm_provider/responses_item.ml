open Types
module Index_map = Map.Make (Int)

type disposition =
  | Pending
  | Open_call
  | Replay of Response_replay.kind * int list
  | Unfinished_call of string option

type t =
  { id : string option
  ; kind : Response_replay.kind option
  ; text_blocks : int Index_map.t
  ; thinking_block : int option
  ; image_block : int option
  ; reasoning : Responses_reasoning_stream.t
  ; disposition : disposition
  }

let unseen =
  { id = None
  ; kind = None
  ; text_blocks = Index_map.empty
  ; thinking_block = None
  ; image_block = None
  ; reasoning = Responses_reasoning_stream.empty
  ; disposition = Pending
  }
;;

let join_kind (held : Response_replay.kind option) (incoming : Response_replay.kind)
  : Response_replay.kind option
  =
  match held, incoming with
  | None, (Message _ | Reasoning | Function_call | Image_generation) -> Some incoming
  | Some (Message held), Message phase ->
    if phase = Response_replay.Absent
    then Some (Message held)
    else if held = Response_replay.Absent || held = phase
    then Some incoming
    else None
  | Some Reasoning, Reasoning
  | Some Function_call, Function_call
  | Some Image_generation, Image_generation -> Some incoming
  | Some (Message _), (Reasoning | Function_call | Image_generation)
  | Some Reasoning, (Message _ | Function_call | Image_generation)
  | Some Function_call, (Message _ | Reasoning | Image_generation)
  | Some Image_generation, (Message _ | Reasoning | Function_call) -> None
;;
