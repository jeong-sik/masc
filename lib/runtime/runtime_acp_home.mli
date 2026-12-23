(** The one folder in which Kimi Code or Mistral Vibe keeps its settings,
    sign-in and sessions.

    A host started with the server's variables saves its session in the
    operator's folder. A host given a folder made for it
    ({!prepare_private}) saves the session there, and the session goes when
    the folder is removed. Measured with kimi 2.10.1 and vibe-acp 3.1.0
    against a stand-in model (2026-12-23): the prompt and the answer were in
    that folder and in no other file, also when the host was killed and when
    the operator's Vibe settings named another folder for sessions. *)

type client =
  | Kimi_code
  | Mistral_vibe

val variable : client -> string
(** The variable that names the folder. *)

val folder_in_user_home : client -> string
(** The folder's name under [HOME] when {!variable} is unset or empty. *)

val folder : env:string array -> client -> (string, string) result
(** The folder of a host started with [env]. [Error] when [env] names no
    absolute one. Vibe reads a leading [~] as [HOME], and Kimi does not. *)

val linked : client -> string list
(** The names {!prepare_private} links when the operator has them: the
    settings and the sign-in, and nothing else. Vibe's settings can name a
    prompt in [prompts], and Vibe does not start without it. The operator's MCP list,
    instructions and skills stay out. Kimi reads its hooks from [config.toml],
    so the operator's hooks run in a private folder as in a Keeper's turn.
    Kimi's [credentials] and [oauth] are folders, so a token it refreshes is
    saved in the operator's folder. Vibe keeps a browser sign-in in the OS
    keychain, which does not depend on the folder. *)

val prepare_private : env:string array -> home:string -> client -> (string array, string) result
(** Link the names of {!linked} from {!folder} into [home], an empty folder,
    and answer [env] with {!variable} set to [home] and, for Vibe, with
    sessions saved in it whatever the settings say. [Error] when {!folder}
    has none, or a link cannot be made. *)
