(** How many bytes one stream event adds to the answer being assembled.

    The assembler refuses an answer whose events add up past its budget. Each
    size counts the text kept for the event and a fixed cost for the record
    that holds it, so a flood of empty deltas is counted too. Sizes saturate
    at [max_int] instead of wrapping. *)

val message_start : id:string -> model:string -> int

val block_start
  :  content_type:string
  -> tool_id:string option
  -> tool_name:string option
  -> int

(** The JSON of a reasoning detail is walked only until its size passes
    [limit]. *)
val delta : limit:int -> Types.content_delta -> int

val inline_content : raw_content:string -> block_indices:int list -> int
val output_items : (Types.Response_replay.kind * int list) list -> int
