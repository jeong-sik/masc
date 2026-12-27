(** One element of the [parts] a Gemini candidate answers with.

    {!read} is the only reading of a part. The stream and the whole response
    both work on {!t}, so neither looks at the JSON again. *)

type media =
  | Image
  | Audio
  | Document

type payload =
  | Text of
      { thought : bool
      ; text : string
      }
  | Function_call of
      { id : string option  (** [None] when Gemini sent none, or a blank one. *)
      ; name : string
      ; args : Yojson.Safe.t  (** An object. The empty one when absent. *)
      }
  | Inline_data of
      { media : media
      ; media_type : string
      ; data : string  (** base64 *)
      }

type t =
  { payload : payload
  ; signature : string option
      (** [thoughtSignature], which goes back with this part in the next
          request. Never blank. *)
  }

(** Official kinds of part that AGENT_CORE does not carry. *)
type unsupported =
  | Executable_code
  | Code_execution_result
  | Tool_call
  | Tool_response
  | Function_response
  | File_data
  | Audio_transcription
  | Streaming_call_arguments
  | Streaming_call_continuation

type read =
  | Part of t
  | Unsupported of unsupported

(** The member that makes a part this kind. *)
val unsupported_wire_name : unsupported -> string

(** Reads the element at [position]. A part holds exactly one payload, and only
    known members. [Error] names the member that is wrong. A part of an
    {!unsupported} kind is checked too, so malformed bytes are never reported
    as a kind this client lacks. *)
val read : position:int -> Yojson.Safe.t -> (read, string) result
