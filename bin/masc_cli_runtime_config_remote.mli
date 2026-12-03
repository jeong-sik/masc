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
    [Error] that says what holds the workspace and that nothing was saved. *)

(** The runtime.toml text the server reads, with the revision and path it
    read it at. *)
type source = { text : string; revision : string; path : string }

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
  { revision : string
  ; standalone : string option
  ; speaking : (string * Voice_config.endpoint_kind option) list
  }

val fetch_voice_ground :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> server -> (voice_ground, string) result

val apply_voice_setup :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> server -> revision:string ->
  Voice_setup.change list -> (unit, string) result

val publish_setup_text :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> server -> source -> text:string ->
  (Runtime.Config_commit_wire.t, Runtime_setup_batch.error) result

val table_store :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> server ->
  (Masc.Runtime_table_edit.store, string) result

val with_client :
  (clock:float Eio.Time.clock_ty Eio.Resource.t -> 'a) -> 'a

type sample_result = Executed of bool | Previously_submitted of Masc.Runtime_sample_receipt.t

val sample :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> server ->
  request_id:Masc.Runtime_sample_receipt.id -> request:Masc.Runtime_token_sample.request ->
  emit:(Yojson.Safe.t -> unit) -> (sample_result, string) result
(** Run a capped sample on the confirmed owner's scheduler. A broken stream
    after submission is never retried on another process. *)

val sample_receipt :
  clock:[> float Eio.Time.clock_ty ] Eio.Resource.t -> server ->
  Masc.Runtime_sample_receipt.id -> (Masc.Runtime_sample_receipt.t, string) result
(** Read the caller's recorded workspace sample without contacting a provider. *)
