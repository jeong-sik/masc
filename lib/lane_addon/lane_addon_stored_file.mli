(** Arguments of an exported tool that name stored files.

    A Keeper knows a long tool result, a finished download or an attachment by
    a reference only. A package marks the argument that takes such a reference
    in the tool's input schema. The host looks the file up for the Keeper that
    calls and hands the worker its bytes beside the arguments. A worker sees no
    path of the store and cannot ask for another file. *)

type mark
(** ["x-io.github.jeong-sik/masc.stored-file": {"max_bytes": N}] on a string of
    the input schema: on an argument, or on what stands in every item of a list,
    however deep under [properties] and [items]. [N] is what the files that one
    call names there may have together, at most
    {!Tool_blob_store.max_served_bytes}. *)

val place : mark -> string
(** Where it stands, as refusals write it: [page], or [pictures/*/artifact] in
    every item of a list. *)

val of_input_schema : Yojson.Safe.t -> (mark list * Yojson.Safe.t, string) result
(** The marks of a tool's input schema, and the schema without them and without
    the webhook recipient's marker. [Error] names a mark of another form, one
    in another place, and any other word of masc's own that this host does not
    know: a package that asks for more than this host does is not started. *)

type reader =
  principal:Lane_addon_call_context.principal -> mark list -> Yojson.Safe.t ->
  (Lane_addon_call_context.sent_files, Lane_addon_call_context.host_refusal) result
(** The files that the marked arguments of a call name. Without such an
    argument nothing is read. *)

val reader : base_path:string -> reader
(** Reads for a Keeper, and for nobody else. A Keeper reads an attachment that
    is open to everybody or that it holds itself, and any tool result or
    download whose sha256 it knows, as [keeper_artifact_read] does. The bytes
    are read whole on a host thread. *)

val no_reader : reader
(** For a worker whose owner gave no store: a call that names a file is refused. *)

val shown :
  base_path:string -> keeper_name:string -> schema:Yojson.Safe.t -> Yojson.Safe.t ->
  (Yojson.Safe.t, string) result
(** The arguments for whoever approves the call: a reference tells them
    nothing, so the file's name and size stand in its place. A file that
    {!reader} refuses is refused here, before anybody is asked. *)
