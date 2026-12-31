type opening =
  | Choose_workspace  (** The person chooses the workspace on the first screen. *)
  | Resume
    (** Opens a previously prepared workspace without reselecting models; it
        never represents persisted configuration as an authenticated runtime. *)
  | Resume_once_confirmed
    (** {!Resume} for a workspace that only the current directory led to: the
        person is asked whether to use it before a server or a model is. *)

type step =
  | Journey of opening  (** The screens, from the workspace on. *)
  | Sandbox
    (** The saved model configuration, resumed at sandbox selection. The caller
        must validate a changed account session first. *)
  | Connect of string
    (** One service, under the name [masc models found] gives it, connected with
        the login or key this computer has. No screen opens. *)

(** Run the release's embedded setup program with the terminal attached.
    No workspace/environment resolution occurs at module initialization. *)
val run : base_path:string option -> port:int option -> step -> int
val python : string -> string option
(** Resolve the packaged interpreter first, then an available PATH interpreter. *)
