(** runtime.toml edits through the running server of the workspace
    (RFC-0482 §3.2). The workspace server that the kernel names as lease owner
    and announcer of the port is the one writer while it runs; the command
    writes the file itself only when nothing holds the lease. *)

type server
(** A server that {!find} named through the kernel. Only {!find} makes one,
    and every request below asks the kernel again right before it sends the
    local-operator session cookie. *)

type target =
  | Running_server of server
  | No_server  (** Nothing holds the lease: the command is the writer. *)

type saved =
  | Unchanged
  | Saved of { path : string }

val find :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  base_path:string -> port:int -> (target, string) result
(** [No_server] when nothing holds the lease of [base_path], without any
    request. [Running_server] when the kernel names the workspace server as
    lease owner and announcer of [port], it answers [/health/ready] with 200,
    and a local-operator session is available. Every other answer is an
    [Error] that says what holds the workspace. *)

val find_to_save :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  base_path:string -> port:int -> (target, string) result
(** {!find} for a command that is about to save: its [Error] also says that
    nothing was saved. *)

type send_error =
  | Not_acted of string
      (** The server did not act on the request: the kernel said it no longer
          holds the workspace before the request was sent, or after a 401 the
          server refused it with. *)
  | Unanswered of string
      (** The connection failed or closed without an answer. The request may
          have reached the server, so its outcome is unknown. *)

val send_error_message : send_error -> string

val post_json :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> server ->
  path:string -> Yojson.Safe.t -> (int * string, send_error) result
(** POST a JSON body to [path] on the server, with the local-operator session.
    Like every request here it asks the kernel first whether [server] still
    holds the workspace, and signs in again once on a 401. [Ok (status, body)]
    whatever the status.

    It sets no time limit of its own. A route that waits on outside work
    bounds that work on the server, where the bound is configured, and
    answers when it ends; a second limit here would only report "unknown"
    for work the server is still finishing. A server that is alive but never
    answers keeps the command waiting until it is interrupted. *)

val post_json_events :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> server ->
  path:string -> Yojson.Safe.t -> emit:(Yojson.Safe.t -> unit) -> (unit, string) result
(** {!post_json} to a route that answers with events, giving [emit] the JSON of
    each as it comes. It is sent once. *)

val refusal : action:string -> status:int -> string -> string
(** The sentence for a non-success answer: [action] names what was refused
    ("the save"), and the server's own sentence follows when the body
    carries one ([Masc.Refusal_sentence.of_body]). *)

type unreachable =
  | Server_not_running
  | Server_unavailable of string
  | Session_unavailable
(** Why there is no server to ask. Nothing was sent. *)

type voice_error =
  | Render_unreachable of unreachable
  | Request_failed of string
  | Render_failed of Masc.Voice_render_error.t
  | Http_status of int
  | Invalid_audio
  | Empty_audio

val find_voice_server :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t ->
  base_path:string -> port:int -> (server, unreachable) result
(** Like [find], following the workspace lease owner's announced port. *)

val render_voice :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> server ->
  agent_id:string -> message:string -> (string, voice_error) result
(** Return encoded audio. Failures never carry a server response body. *)

type transcribe_error =
  | Transcribe_unreachable of unreachable
  | Transcribe_not_sent of string
      (** The server that was found is no longer the workspace's. The recording
          was not sent to it, or it refused the session without reading it. *)
  | Transcribe_refused of { status : int; sentence : string }
      (** The server refused the caller or the size of the recording before it
          asked a transcription service. *)
  | Transcribe_unanswered of string
      (** No answer came. The recording may have been sent. *)
  | Transcribe_failed of Masc.Voice_transcription_failure.t
  | Transcribe_http_status of int
  | Transcribe_unreadable
      (** A success answer without a transcript. *)

val transcribe_voice :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> server ->
  hints:Voice_transcription_hints.t -> content_type:string -> recording:string ->
  (Yojson.Safe.t, transcribe_error) result
(** The server's answer, {!Masc.Voice_bridge.transcription_json}. *)

(** The runtime.toml text the server reads, with the revision and path it
    read it at. *)
type source = { text : string; revision : Runtime_config_projection.config_source_revision; path : string }

val fetch :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> server -> (source, string) result

val save :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> server ->
  edit:(string -> (string, string) result) -> (saved, string) result

val store :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> server -> source -> edited:string ->
  (saved, string) result
(** Save [edited] over [source] with the revision and path it was read at. *)

type store_error =
  | Changed_on_server
  | Not_stored of string
  | Unanswered of string

val store_source :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> server -> source -> edited:string ->
  (saved, store_error) result
(** The same save with its typed outcome, for edits that can safely make a
    fresh decision on a confirmed revision conflict. *)

val store_error_message : store_error -> string

(** What voice-local-setup decides its changes against. *)
type voice_ground =
  { revision : Runtime_config_projection.config_source_revision
  ; standalone : string option
  ; speaking : (string * Voice_config.endpoint_kind option) list
  ; hearing : (string * Voice_config.endpoint_kind option) list
  }

val fetch_voice_ground :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> server -> (voice_ground, string) result

val apply_voice_setup :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> server -> revision:Runtime_config_projection.config_source_revision ->
  Voice_setup.change list -> (unit, string) result

val table_store :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> server ->
  (Masc.Runtime_table_edit.store, string) result

val with_client :
  (clock:float Eio.Time.clock_ty Eio.Resource.t -> 'a) -> 'a

val sample :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> server ->
  request_id:Masc.Runtime_sample_receipt.id -> request:Masc.Runtime_token_sample.request ->
  emit:(Yojson.Safe.t -> unit) -> (Masc.Runtime_sample_client.outcome, string) result
(** Submit on the confirmed owner's scheduler. An interrupted stream can
    return the receipt read from the same workspace. *)

val sample_receipt :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> server ->
  Masc.Runtime_sample_receipt.id -> (Masc.Runtime_sample_receipt.t, string) result
(** Read the caller's recorded workspace sample without contacting a provider. *)
