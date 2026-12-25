(** The request fields that ask a provider for a stream. *)

type fields =
  | Stream_only
  | Stream_with_usage
      (** Also [stream_options.include_usage]. OpenAI-compatible providers
          leave token usage out of a stream unless a request asks for it.
          Providers that always stream their usage must not receive it. *)

val encode : fields:fields -> Yojson.Safe.t -> (string, string) result
(** The request bytes with [fields] first. A field the request already has is
    replaced, so no key appears twice. A request that is not a JSON object is
    an [Error] with its reason, never an unstreamed request. *)
