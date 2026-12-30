(** The pictures a browser workflow took, on their way from the browser to the
    model.

    A workflow's answer lists them under ["pictures"], one entry for each
    [screenshot] step that came back, in step order: which step it is, where on
    the page its pixels are, and what became of it. The pixels are never in the
    answer a Keeper reads. Inside the worker an entry holds them as base64
    ([data]); on the worker's reply they are MCP image blocks, which [content]
    names by position; the server keeps each one as an attachment and shows it
    to the model as an image block. A picture that did not come through says why
    ([unavailable]). The step was done either way, so it never fails the
    workflow. *)

type place =
  { url : string
  ; title : string
  ; viewport : Browser_lane.Pointer.viewport
  ; region : Browser_lane.Native_workflow.region
      (** The part of the viewport the picture shows. *)
  ; clicks : int list
      (** The steps whose click is to be marked on this picture: it shows the
          place of the click in the viewport the click was made in. A click is
          on one picture only, the last such one before it or, without one, the
          first after it. [landed] in the step's row says where. *)
  }

val taken : index:int -> (place, string) result -> (string, string) result -> Yojson.Safe.t
(** The entry, inside the worker, of the picture that step [index] took: where
    its pixels are, or why that cannot be said, and its PNG bytes, or why there
    are none. *)

val fields : Yojson.Safe.t list -> (string * Yojson.Safe.t) list
(** What these entries add to the workflow's answer: nothing without one. *)

val send : room:int -> Yojson.Safe.t -> Yojson.Safe.t * Mcp_protocol.Mcp_types.tool_content list
(** The worker's reply with the pixels taken out of it, and the image blocks to
    send after its text. The blocks take at most [room] bytes of the reply line;
    a picture that does not fit is left out and its entry says so. An entry
    without its picture is longer than one with it, so what [send ~room:0]
    answers is the most the reply without blocks can measure. *)

val receive :
  store:(string -> (Attachment_store.meta, string) result) ->
  Mcp_protocol.Mcp_types.tool_result ->
  Mcp_protocol.Mcp_types.tool_result * Llm_provider.Types.content_block list
(** On the server, the reply of a workflow with its image blocks taken out: each
    entry gets the picture's size and its attachment, or why [store] kept none.
    The content blocks show the model each picture under a line that names its
    step and attachment and says how its pixels are given to [mouse.click]. *)
