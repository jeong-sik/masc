(** The client submits a hosted sample once. A final SSE event carries its
    verdict after all output. A receipt can establish what the workspace
    recorded even when part of the output never reached the client. *)

type outcome =
  | Executed of bool
  | Previously_submitted of Runtime_sample_receipt.t
  | Interrupted of { receipt : Runtime_sample_receipt.t; reason : string }

val parse_receipt : Runtime_sample_receipt.id -> string -> (Runtime_sample_receipt.t, string) result

val submit :
  request_id:Runtime_sample_receipt.id -> request:Runtime_token_sample.request ->
  emit:(Yojson.Safe.t -> unit) ->
  post:(body:string -> on_chunk:(string -> unit) ->
    (unit Masc_http_client.Pool.stream_outcome, Masc_http_client.failure) result) ->
  lookup:(Runtime_sample_receipt.id -> (string, string) result) ->
  (outcome, string) result
(** [lookup] reads a receipt from the same authenticated workspace. An
    ambiguous submission gets one lookup. A receipt must match both the
    caller's ID and the input. No sample is dispatched by [lookup]. *)
